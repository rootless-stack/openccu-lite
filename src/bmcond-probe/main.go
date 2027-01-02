// bmcond-probe reads the two client ports once, before the daemons start.
// It never opens the physical transport or changes the module's mode.
package main

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"time"
)

type identity struct {
	Application string `json:"application"`
	Hardware    string `json:"hardware"`
	Serial      string `json:"serial"`
	SGTIN       string `json:"sgtin"`
	BidCos      string `json:"hmrf_address"`
	HmIP        string `json:"hmip_address"`
	Version     string `json:"version"`
}

// HMUART framing, as implemented by vendor/bmcond/frame.c. The length
// includes destination and counter. CRC covers the unescaped frame.
func checksum(data []byte) uint16 {
	crc := uint16(0xd77f)
	for _, b := range data {
		crc ^= uint16(b) << 8
		for range 8 {
			if crc&0x8000 != 0 {
				crc = crc<<1 ^ 0x8005
			} else {
				crc <<= 1
			}
		}
	}
	return crc
}

func encode(dst, cnt byte, payload []byte) []byte {
	frame := binary.BigEndian.AppendUint16([]byte{0xfd}, uint16(2+len(payload)))
	frame = append(frame, dst, cnt)
	frame = append(frame, payload...)
	frame = binary.BigEndian.AppendUint16(frame, checksum(frame))
	wire := []byte{0xfd}
	for _, b := range frame[1:] {
		if b == 0xfc || b == 0xfd {
			wire = append(wire, 0xfc)
			b ^= 0x80
		}
		wire = append(wire, b)
	}
	return wire
}

func readFrame(r *bufio.Reader) ([]byte, error) {
	var frame []byte
	for {
		b, err := r.ReadByte()
		if err != nil {
			return nil, err
		}
		if b == 0xfd {
			frame = append(frame[:0], b)
			continue
		}
		if len(frame) == 0 {
			continue
		}
		if b == 0xfc {
			b, err = r.ReadByte()
			if err != nil {
				return nil, err
			}
			if b != 0x7c && b != 0x7d {
				return nil, errors.New("invalid escape")
			}
			b ^= 0x80
		}
		frame = append(frame, b)
		if len(frame) < 3 {
			continue
		}
		n := int(binary.BigEndian.Uint16(frame[1:3]))
		if n < 3 || n > 2050 {
			return nil, errors.New("invalid frame length")
		}
		if len(frame) == n+5 {
			if checksum(frame[:n+3]) != binary.BigEndian.Uint16(frame[n+3:]) {
				return nil, errors.New("invalid checksum")
			}
			return frame[3 : n+3], nil
		}
	}
}

type port struct {
	net.Conn
	r       *bufio.Reader
	counter byte
}

func connect(path string, deadline time.Time) (*port, error) {
	c, err := (&net.Dialer{Deadline: deadline}).Dial("unix", path)
	if err != nil {
		return nil, err
	}
	if err = c.SetDeadline(deadline); err != nil {
		c.Close()
		return nil, err
	}
	return &port{Conn: c, r: bufio.NewReader(c)}, nil
}

func (p *port) query(dst, cmd, ack, status byte) ([]byte, error) {
	p.counter++
	if _, err := p.Write(encode(dst, p.counter, []byte{cmd})); err != nil {
		return nil, err
	}
	for {
		f, err := readFrame(p.r)
		if err != nil {
			return nil, fmt.Errorf("query %02x/%02x: %w", dst, cmd, err)
		}
		// Ignore unsolicited events, including the BidCos greeting.
		if f[0] != dst || f[1] != p.counter || f[2] != ack {
			continue
		}
		if len(f) < 4 || f[3] != status {
			return nil, fmt.Errorf("query %02x/%02x refused", dst, cmd)
		}
		return f[4:], nil
	}
}

var serialPattern = regexp.MustCompile(`^[A-Za-z0-9]{10}$`)

func probe(dir string, deadline time.Time) (identity, error) {
	var id identity
	h, err := connect(filepath.Join(dir, "mmd_hmip.sock"), deadline)
	if err != nil {
		return id, err
	}
	defer h.Close()
	b, err := connect(filepath.Join(dir, "mmd_bidcos.sock"), deadline)
	if err != nil {
		return id, err
	}
	defer b.Close()

	// bmcond serves the SGTIN and application version from its inventory.
	// The adapter and HmIP queries go through to the module.
	sg, err := h.query(0xfe, 4, 5, 1)
	if err != nil {
		return id, err
	}
	if len(sg) != 12 || sg[0] != 0x30 {
		return id, errors.New("invalid SGTIN")
	}
	id.SGTIN = fmt.Sprintf("%X", sg)
	hw, err := h.query(1, 9, 4, 1)
	if err != nil {
		return id, err
	}
	if len(hw) != 1 {
		return id, errors.New("invalid MCU type")
	}
	switch hw[0] {
	case 1:
		id.Hardware = "HMIP-RFUSB"
	case 3:
		id.Hardware = "HM-MOD-RPI-PCB"
	case 4:
		id.Hardware = "RPI-RF-MOD"
	default:
		return id, errors.New("unsupported MCU type")
	}
	fw, err := h.query(1, 2, 4, 1)
	if err != nil {
		return id, err
	}
	if len(fw) != 3 && len(fw) != 9 {
		return id, errors.New("invalid application version")
	}
	id.Version = fmt.Sprintf("%d.%d.%d", fw[0], fw[1], fw[2])
	addr, err := h.query(2, 1, 6, 1)
	if err != nil {
		return id, err
	}
	if len(addr) != 3 || bytes.Equal(addr, []byte{0, 0, 0}) {
		return id, errors.New("invalid HmIP address")
	}
	id.HmIP = fmt.Sprintf("0x%X", addr)

	// The BidCos port emulates rfd's system and transceiver commands.
	// Read the factory address (0x10), never the configured central address.
	rf, err := b.query(1, 0x10, 4, 7)
	if err != nil {
		return id, err
	}
	if len(rf) != 5 || rf[0] != 0 || rf[1] != 1 {
		return id, errors.New("invalid BidCos address reply")
	}
	addr = rf[2:]
	if hw[0] == 3 {
		serial, err := b.query(0, 0x0b, 4, 2)
		if err != nil {
			return id, err
		}
		if !serialPattern.Match(serial) {
			return id, errors.New("invalid module serial")
		}
		id.Serial = string(serial)
	} else {
		// Match piVCCU detect_radio_module for RPI-RF-MOD and RFUSB.
		id.Serial = id.SGTIN[14:]
		if bytes.Equal(addr, []byte{0, 0, 0}) || (addr[1] == 0xff && addr[2] == 0xff) {
			addr = []byte{0xff, sg[10], sg[11]}
			if addr[1] == 0xff && addr[2] == 0xff {
				addr[2] = 0xfe
			}
		}
	}
	if bytes.Equal(addr, []byte{0, 0, 0}) {
		return id, errors.New("invalid BidCos address")
	}
	// bmcond serves the BidCos port only for DualCoPro firmware.
	id.Application = "DualCoPro_App"
	id.BidCos = fmt.Sprintf("0x%X", addr)
	return id, nil
}

func run(dir, root string, deadline time.Time, out io.Writer) error {
	// Docker Engine may restore radio-init before bmcond, ignoring depends_on.
	for {
		id, err := probe(dir, deadline)
		if err == nil {
			if err := checkIdentity(root, id.SGTIN, os.Getenv("BMCOND_ACCEPT_SGTIN")); err != nil {
				return err
			}
			return json.NewEncoder(out).Encode(id)
		}
		if time.Until(deadline) <= time.Second {
			return err
		}
		time.Sleep(time.Second)
	}
}

func main() {
	if err := run("/var/bmcond", "/usr/local", time.Now().Add(8*time.Second), os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, "bmcond-probe:", err)
		if errors.Is(err, errReplacement) {
			os.Exit(2)
		}
		os.Exit(1)
	}
}
