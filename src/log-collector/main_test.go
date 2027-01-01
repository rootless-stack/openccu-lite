package main

import (
	"bufio"
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/vmihailenco/msgpack/v5"
)

func TestDockerRecords(t *testing.T) {
	var wire bytes.Buffer
	enc := msgpack.NewEncoder(&wire)
	for _, service := range []string{"rfd", "lan", "../other"} {
		wire.Write([]byte{0x94, 0xa0, 0xd7, 0, 0, 0, 0, 1, 0, 0, 0, 2})
		if err := enc.Encode(map[string]string{
			"com.docker.compose.service": service,
			"source":                     "stderr",
			"log":                        "hello",
		}); err != nil {
			t.Fatal(err)
		}
		wire.WriteByte(0x80) // empty options
	}
	reader := bufio.NewReader(&wire)
	for _, expected := range []string{"openccu-rfd.log", "openccu-relay.log"} {
		name, line, err := receive(reader)
		if err != nil || name != expected || line != "1970-01-01T00:00:01.000000002Z stderr F hello\n" {
			t.Fatalf("got %q %q %v", name, line, err)
		}
	}
	if _, _, err := receive(reader); err == nil {
		t.Fatal("accepted unknown service")
	}
}

func TestRetention(t *testing.T) {
	c := collector{dir: t.TempDir()}
	for _, line := range []string{strings.Repeat("x", maxFile), "new\n"} {
		if err := c.append("service.log", line); err != nil {
			t.Fatal(err)
		}
	}
	data, err := os.ReadFile(filepath.Join(c.dir, "service.log"))
	if err != nil || string(data) != "new\n" {
		t.Fatalf("rotation: %d bytes, %v", len(data), err)
	}
}
