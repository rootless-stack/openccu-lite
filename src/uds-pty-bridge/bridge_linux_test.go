package main

import (
	"bytes"
	"errors"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

// Re-exec the test binary as the CLI unless testing a standalone build.
func TestMain(m *testing.M) {
	if os.Getenv("BRIDGE_TEST_CHILD") == "1" {
		main()
		return
	}
	os.Exit(m.Run())
}

const timeout = 8 * time.Second

type fixture struct {
	t            *testing.T
	socket, link string
	cmd          *exec.Cmd
	done         chan struct{}
	listener     *net.UnixListener
}

func start(t *testing.T, listen bool) *fixture {
	t.Helper()
	dir := t.TempDir()
	f := &fixture{t: t, socket: filepath.Join(dir, "sock"), link: filepath.Join(dir, "tty"), done: make(chan struct{})}
	if listen {
		f.listen()
	}
	bin := os.Getenv("BRIDGE_BIN")
	if bin == "" {
		bin = os.Args[0]
	}
	f.cmd = exec.Command(bin, f.socket, f.link)
	f.cmd.Env = append(os.Environ(), "BRIDGE_TEST_CHILD=1")
	f.cmd.Stderr = os.Stderr
	if err := f.cmd.Start(); err != nil {
		t.Fatal(err)
	}
	go func() { _ = f.cmd.Wait(); close(f.done) }()
	t.Cleanup(func() {
		select {
		case <-f.done:
			return
		default:
			_ = f.cmd.Process.Kill()
			<-f.done
		}
	})
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if s, err := os.Stat(f.link); err == nil && s.Mode()&os.ModeCharDevice != 0 {
			if s.Mode().Perm() != 0660 {
				t.Fatalf("PTY mode %v", s.Mode())
			}
			return f
		}
		select {
		case <-f.done:
			t.Fatal("premature exit")
		case <-time.After(5 * time.Millisecond):
		}
	}
	t.Fatal("no PTY published")
	return nil
}

func (f *fixture) listen() {
	l, err := net.ListenUnix("unix", &net.UnixAddr{Name: f.socket, Net: "unix"})
	if err != nil {
		f.t.Fatal(err)
	}
	f.listener = l
	f.t.Cleanup(func() { l.Close() })
}

func (f *fixture) open() *os.File {
	p, err := os.OpenFile(f.link, os.O_RDWR|unix.O_NOCTTY|unix.O_NONBLOCK, 0)
	if err != nil {
		f.t.Fatal(err)
	}
	f.t.Cleanup(func() { p.Close() })
	if err = p.SetDeadline(time.Now().Add(timeout)); err != nil {
		f.t.Fatal(err)
	}
	return p
}

func (f *fixture) accept() *net.UnixConn {
	f.listener.SetDeadline(time.Now().Add(timeout))
	c, err := f.listener.AcceptUnix()
	if err != nil {
		f.t.Fatal(err)
	}
	f.t.Cleanup(func() { c.Close() })
	c.SetDeadline(time.Now().Add(timeout))
	return c
}

func (f *fixture) wait(code int) {
	f.t.Helper()
	select {
	case <-f.done:
	case <-time.After(timeout):
		f.t.Fatal("bridge did not exit")
	}
	if got := f.cmd.ProcessState.ExitCode(); got != code {
		f.t.Fatalf("exit %d, want %d", got, code)
	}
	for _, file := range []string{f.link, f.link + ".connected"} {
		if _, err := os.Lstat(file); !errors.Is(err, os.ErrNotExist) {
			f.t.Fatalf("stale %s: %v", file, err)
		}
	}
}

func send(t *testing.T, w io.Writer, data []byte) {
	t.Helper()
	if n, err := w.Write(data); err != nil || n != len(data) {
		t.Fatalf("write %d/%d: %v", n, len(data), err)
	}
}

func expect(t *testing.T, r io.Reader, want []byte) {
	t.Helper()
	got := make([]byte, len(want))
	if n, err := io.ReadFull(r, got); err != nil {
		t.Fatalf("read %d/%d: %v", n, len(want), err)
	}
	if !bytes.Equal(got, want) {
		t.Fatal("byte mismatch")
	}
}

func payload(n int) []byte {
	data := make([]byte, n)
	for i := range data {
		data[i] = byte(i)
	}
	return data
}

func TestSessions(t *testing.T) {
	f := start(t, true)
	f.listener.SetDeadline(time.Now().Add(100 * time.Millisecond))
	if c, err := f.listener.AcceptUnix(); !errors.Is(err, os.ErrDeadlineExceeded) {
		if c != nil {
			c.Close()
		}
		t.Fatalf("expected no session before open, got %v", err)
	}
	for i := range 10 {
		p := f.open()
		c := f.accept()
		data := payload(8192 + i)
		send(t, p, data)
		expect(t, c, data)
		send(t, c, data)
		expect(t, p, data)
		// Synchronize with the bridge by reading a marker before leaving
		// unread bytes on the slave. They must never reach the next client.
		send(t, c, []byte("!stale"))
		expect(t, p, []byte("!"))
		p.Close()
		if n, err := c.Read(make([]byte, 1)); n != 0 || err != io.EOF {
			t.Fatalf("session survived close: %v", err)
		}
		c.Close()
	}
}

func TestDuplexBackpressureAndEOF(t *testing.T) {
	f := start(t, true)
	p := f.open()
	c := f.accept()
	burst := payload(49152)
	send(t, c, burst)
	expect(t, p, burst[:1])
	send(t, p, []byte("reverse"))
	expect(t, c, []byte("reverse"))
	expect(t, p, burst[1:])
	// Force multiple blocks to be readable at the same time as HUP.
	if err := f.cmd.Process.Signal(syscall.SIGSTOP); err != nil {
		t.Fatal(err)
	}
	send(t, c, burst)
	c.Close()
	if err := f.cmd.Process.Signal(syscall.SIGCONT); err != nil {
		t.Fatal(err)
	}
	expect(t, p, burst)
	f.wait(1)
}

func TestStalledReader(t *testing.T) {
	f := start(t, true)
	f.open()
	c := f.accept()
	send(t, c, payload(65536))
	f.wait(1)
}

func TestDelayedListener(t *testing.T) {
	f := start(t, false)
	p := f.open()
	send(t, p, []byte("early"))
	time.Sleep(100 * time.Millisecond)
	f.listen()
	expect(t, f.accept(), []byte("early"))
}

func TestTermination(t *testing.T) {
	for _, state := range []string{"waiting", "connecting", "connected"} {
		t.Run(state, func(t *testing.T) {
			f := start(t, state == "connected")
			if state != "waiting" {
				f.open()
			}
			if state == "connected" {
				f.accept()
			}
			if err := f.cmd.Process.Signal(syscall.SIGTERM); err != nil {
				t.Fatal(err)
			}
			f.wait(0)
		})
	}
}

// Exercise multiple buffer boundaries in each direction at the same time.
func TestConcurrentDuplex(t *testing.T) {
	f := start(t, true)
	p := f.open()
	c := f.accept()
	a, b := payload(512*1024+17), payload(512*1024+31)
	for i := range b {
		b[i] ^= 0xa5
	}
	done := make(chan error, 2)
	write := func(w io.Writer, data []byte) {
		_, err := io.Copy(w, bytes.NewReader(data))
		done <- err
	}
	go write(p, a)
	go write(c, b)
	expect(t, c, a)
	expect(t, p, b)
	for range 2 {
		if err := <-done; err != nil {
			t.Fatal(err)
		}
	}
}
