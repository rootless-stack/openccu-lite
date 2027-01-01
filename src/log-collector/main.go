// log-collector receives Docker's Fluent Forward Message events and writes CRI files.
package main

import (
	"bufio"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/vmihailenco/msgpack/v5"
)

const maxFile = 256 << 10

type collector struct {
	dir string
	mu  sync.Mutex
}

// Docker sends [tag, time, record, options]. Only decode the flat string map emitted by
// its Fluentd driver. Bound the frame before decoding variable-length fields.
func receive(input *bufio.Reader) (string, string, error) {
	frame := &io.LimitedReader{R: input, N: 128 << 10}
	decoder := msgpack.NewDecoder(&byteReader{frame})
	count, err := decoder.DecodeArrayLen()
	if err != nil {
		return "", "", err
	}
	if count != 3 && count != 4 {
		return "", "", errors.New("expected a Forward Message")
	}
	if _, err := decoder.DecodeString(); err != nil {
		return "", "", err
	}
	// fluentd-sub-second-precision uses Fluent EventTime (extension 0).
	kind, size, err := decoder.DecodeExtHeader()
	if err != nil || kind != 0 || size != 8 {
		return "", "", errors.New("expected Fluent EventTime")
	}
	var stamp [8]byte
	if _, err := io.ReadFull(frame, stamp[:]); err != nil {
		return "", "", err
	}
	t := time.Unix(int64(binary.BigEndian.Uint32(stamp[:4])), int64(binary.BigEndian.Uint32(stamp[4:]))).UTC()
	fields, err := decoder.DecodeMapLen()
	if err != nil || fields < 1 || fields > 32 {
		return "", "", errors.New("invalid log record")
	}
	record := make(map[string]string, fields)
	for range fields {
		key, err := decoder.DecodeString()
		if err != nil {
			return "", "", err
		}
		value, err := decoder.DecodeString()
		if err != nil {
			return "", "", err
		}
		record[key] = value
	}
	if count == 4 {
		// Docker uses an empty options map with acknowledgement disabled.
		options, err := decoder.DecodeMapLen()
		if err != nil || options != 0 {
			return "", "", errors.New("unsupported Forward options")
		}
	}
	service := record["com.docker.compose.service"]
	switch service {
	case "lan":
		service = "relay"
	case "radio-init", "bmcond", "multimacd", "hmipserver", "rfd", "hs485d", "hmlangw", "occulited", "logic", "hmm":
	default:
		return "", "", errors.New("unknown service")
	}
	stream := record["source"]
	if stream != "stdout" && stream != "stderr" {
		return "", "", errors.New("invalid stream")
	}
	flag := "F"
	if record["partial_message"] == "true" && record["partial_last"] != "true" {
		flag = "P"
	}
	message := strings.ReplaceAll(record["log"], "\n", `\n`)
	line := fmt.Sprintf("%s %s %s %s\n", t.Format(time.RFC3339Nano), stream, flag, message)
	return "openccu-" + service + ".log", line, nil
}

// Implement io.ByteScanner so the decoder never reads ahead into another frame.
type byteReader struct{ *io.LimitedReader }

func (r *byteReader) ReadByte() (byte, error) {
	var b [1]byte
	_, err := io.ReadFull(r, b[:])
	return b[0], err
}

func (r *byteReader) UnreadByte() error {
	if err := r.R.(*bufio.Reader).UnreadByte(); err != nil {
		return err
	}
	r.N++
	return nil
}

func (c *collector) append(name, line string) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	path := filepath.Join(c.dir, name)
	file, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return err
	}
	if info.Size()+int64(len(line)) > maxFile {
		if err := file.Truncate(0); err != nil {
			return err
		}
	}
	_, err = file.WriteString(line)
	return err
}

func (c *collector) serve(conn net.Conn) {
	defer conn.Close()
	input := bufio.NewReader(conn)
	for {
		name, line, err := receive(input)
		if err != nil {
			if !errors.Is(err, io.EOF) {
				log.Print(err)
			}
			return
		}
		if err := c.append(name, line); err != nil {
			log.Print(err)
			return
		}
	}
}

func main() {
	listener, err := net.Listen("tcp", ":24224")
	if err != nil {
		log.Fatal(err)
	}
	c := collector{dir: "/run/openccu-logs"}
	slots := make(chan struct{}, 32)
	for {
		conn, err := listener.Accept()
		if err != nil {
			log.Fatal(err)
		}
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				c.serve(conn)
			}()
		default:
			conn.Close()
		}
	}
}
