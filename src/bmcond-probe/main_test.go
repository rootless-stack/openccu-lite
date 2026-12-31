package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"net"
	"path/filepath"
	"testing"
	"time"
)

func TestFrame(t *testing.T) {
	wire := encode(0xfc, 0xfd, []byte{0xfc, 0xfd})
	got, err := readFrame(bufio.NewReader(bytes.NewReader(append([]byte{0, 0xfd, 0}, wire...))))
	if err != nil || !bytes.Equal(got, []byte{0xfc, 0xfd, 0xfc, 0xfd}) {
		t.Fatalf("%x: %v", got, err)
	}
	wire[len(wire)-1] ^= 1
	for _, bad := range [][]byte{wire, {0xfd, 0, 2}, {0xfd, 0xff, 0xff}, {0xfd, 0xfc, 1}, {0xfd, 0xfc}, {0xfd, 0, 3, 1}} {
		if _, err := readFrame(bufio.NewReader(bytes.NewReader(bad))); err == nil {
			t.Errorf("accepted %x", bad)
		}
	}
}

type exchange struct {
	dst, cmd byte
	reply    []byte
}

func serve(t *testing.T, dir, name string, steps ...exchange) {
	t.Helper()
	l, err := net.Listen("unix", filepath.Join(dir, "mmd_"+name+".sock"))
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan struct{})
	t.Cleanup(func() { l.Close(); <-done })
	go func() {
		defer close(done)
		c, err := l.Accept()
		if err != nil {
			t.Error(err)
			return
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(3 * time.Second))
		r := bufio.NewReader(c)
		for i, s := range steps {
			req, err := readFrame(r)
			if err != nil || !bytes.Equal(req, []byte{s.dst, byte(i + 1), s.cmd}) {
				t.Errorf("%s request %x: %v", name, req, err)
				return
			}
			// An unsolicited event and a stale reply can precede a split response.
			data := encode(0, 0, []byte{1})
			data = append(data, encode(s.dst, req[1]-1, []byte{s.reply[0], 0})...)
			data = append(data, encode(s.dst, req[1], s.reply)...)
			for _, b := range data {
				if _, err := c.Write([]byte{b}); err != nil {
					t.Error(err)
					return
				}
			}
		}
	}()
}

func TestProbe(t *testing.T) {
	for _, tc := range []struct {
		mcu           byte
		name, address string
		rf            []byte
	}{
		{1, "HMIP-RFUSB", "0xFF0A03", []byte{0, 0, 0}},
		{4, "RPI-RF-MOD", "0x1E0A02", []byte{0x1e, 0x0a, 2}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			serve(t, dir, "hmip",
				exchange{0xfe, 4, []byte{5, 1, 0x30, 0x14, 0xf7, 0x11, 0xa0, 0, 4, 0, 0, 0, 10, 3}},
				exchange{1, 9, []byte{4, 1, tc.mcu}},
				exchange{1, 2, []byte{4, 1, 4, 4, 22}},
				exchange{2, 1, []byte{6, 1, 0x3f, 0x0a, 0x15}})
			serve(t, dir, "bidcos", exchange{1, 16, append([]byte{4, 7, 0, 1}, tc.rf...)})
			var out bytes.Buffer
			if err := run(dir, time.Now().Add(time.Second), &out); err != nil {
				t.Fatal(err)
			}
			var got identity
			if err := json.Unmarshal(out.Bytes(), &got); err != nil {
				t.Fatal(err)
			}
			want := identity{"DualCoPro_App", tc.name, "0000000A03", "3014F711A000040000000A03", tc.address, "0x3F0A15", "4.4.22"}
			if got != want {
				t.Errorf("got %+v, want %+v", got, want)
			}
		})
	}
}

func TestNoPartialIdentity(t *testing.T) {
	for _, reply := range [][]byte{{5, 0}, {5, 1, 0x30}} {
		dir := t.TempDir()
		serve(t, dir, "hmip", exchange{0xfe, 4, reply})
		serve(t, dir, "bidcos")
		var out bytes.Buffer
		if err := run(dir, time.Now().Add(time.Second), &out); err == nil || out.Len() != 0 {
			t.Errorf("reply %x: %v %q", reply, err, out.String())
		}
	}
}

func TestSilentPorts(t *testing.T) {
	dir := t.TempDir()
	for _, name := range []string{"bidcos", "hmip"} {
		l, err := net.Listen("unix", filepath.Join(dir, "mmd_"+name+".sock"))
		if err != nil {
			t.Fatal(err)
		}
		defer l.Close()
	}
	var out bytes.Buffer
	if err := run(dir, time.Now().Add(100*time.Millisecond), &out); err == nil || out.Len() != 0 {
		t.Fatalf("timeout: %v %q", err, out.String())
	}
}
