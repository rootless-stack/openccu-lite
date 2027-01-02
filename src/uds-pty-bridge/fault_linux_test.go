package main

import (
	"errors"
	"io"
	"os"
	"syscall"
	"testing"
	"time"
)

// Transfer data before injecting faults. Accept alone can return
// before the bridge has completed its post-connect identity check.
func TestSocketIdentity(t *testing.T) {
	for _, fault := range []string{"unlink", "replace", "replace-idle"} {
		t.Run(fault, func(t *testing.T) {
			t.Parallel()
			f := start(t, true)
			p := f.open()
			old := f.accept()
			send(t, p, []byte("ready"))
			expect(t, old, []byte("ready"))
			if err := os.Remove(f.socket); err != nil {
				t.Fatal(err)
			}
			if fault != "unlink" {
				f.listen()
			}
			if fault == "replace" {
				send(t, p, []byte("must not reach old backend"))
			}
			f.wait(1)
			if n, err := old.Read(make([]byte, 64)); n != 0 || err != io.EOF {
				t.Fatalf("old session received %d bytes: %v", n, err)
			}
		})
	}
}

func TestHalfClose(t *testing.T) {
	for _, side := range []string{"read", "write"} {
		t.Run(side, func(t *testing.T) {
			f := start(t, true)
			p := f.open()
			c := f.accept()
			if side == "read" {
				if err := c.CloseRead(); err != nil {
					t.Fatal(err)
				}
				send(t, p, []byte("request"))
			} else {
				send(t, c, []byte("final"))
				if err := c.CloseWrite(); err != nil {
					t.Fatal(err)
				}
				expect(t, p, []byte("final"))
			}
			f.wait(1)
		})
	}
}

func TestQuietSession(t *testing.T) {
	t.Parallel()
	f := start(t, true)
	p := f.open()
	c := f.accept()
	time.Sleep(stallTimeout + pollInterval)
	send(t, p, []byte("still here"))
	expect(t, c, []byte("still here"))
	send(t, c, []byte("yes"))
	expect(t, p, []byte("yes"))
}

func TestInvalidEndpoint(t *testing.T) {
	t.Run("regular-file", func(t *testing.T) {
		f := start(t, false)
		if err := os.WriteFile(f.socket, nil, 0600); err != nil {
			t.Fatal(err)
		}
		f.open()
		f.wait(1)
	})
	t.Run("permission-denied", func(t *testing.T) {
		if os.Geteuid() == 0 {
			t.Skip("root bypasses socket permissions")
		}
		f := start(t, true)
		if err := os.Chmod(f.socket, 0); err != nil {
			t.Fatal(err)
		}
		f.open()
		f.wait(1)
	})
}

func TestStaleListener(t *testing.T) {
	f := start(t, true)
	f.listener.SetUnlinkOnClose(false)
	f.listener.Close()
	p := f.open()
	send(t, p, []byte("queued"))
	time.Sleep(100 * time.Millisecond)
	if err := os.Remove(f.socket); err != nil {
		t.Fatal(err)
	}
	f.listen()
	expect(t, f.accept(), []byte("queued"))
}

func TestStoppedBackend(t *testing.T) {
	t.Parallel()
	f := start(t, true)
	p := f.open()
	c := f.accept()
	// Once the kernel queues fill, failure must be bounded. A stalled
	// backend must not prevent the reverse direction from making progress.
	if err := p.SetWriteDeadline(time.Now().Add(500 * time.Millisecond)); err != nil {
		t.Fatal(err)
	}
	if _, err := p.Write(payload(4 << 20)); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatalf("expected backpressure, got %v", err)
	}
	send(t, c, []byte("reverse"))
	expect(t, p, []byte("reverse"))
	f.wait(1)
}

func TestSignalWhileBlocked(t *testing.T) {
	f := start(t, true)
	p := f.open()
	c := f.accept()
	send(t, c, payload(65536))
	expect(t, p, []byte{0})
	if err := f.cmd.Process.Signal(syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}
	f.wait(0)
}

func TestMarkerCollision(t *testing.T) {
	f := start(t, true)
	if err := os.WriteFile(f.link+".connected", []byte("existing"), 0600); err != nil {
		t.Fatal(err)
	}
	f.open()
	select {
	case <-f.done:
	case <-time.After(timeout):
		t.Fatal("did not reject existing marker")
	}
	data, err := os.ReadFile(f.link + ".connected")
	if err != nil || string(data) != "existing" || f.cmd.ProcessState.ExitCode() != 1 {
		t.Fatalf("marker collision: %q, %v, %v", data, err, f.cmd.ProcessState)
	}
}

func TestSimultaneousClose(t *testing.T) {
	f := start(t, true)
	p := f.open()
	c := f.accept()
	send(t, p, []byte("one"))
	expect(t, c, []byte("one"))
	// Queue both hangups before resuming the relay. The PTY close ends
	// the session, so a new open must be able to establish a fresh one.
	if err := f.cmd.Process.Signal(syscall.SIGSTOP); err != nil {
		t.Fatal(err)
	}
	p.Close()
	c.Close()
	if err := f.cmd.Process.Signal(syscall.SIGCONT); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(timeout)
	for {
		if _, err := os.Stat(f.link + ".connected"); errors.Is(err, os.ErrNotExist) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("session did not end")
		}
		time.Sleep(10 * time.Millisecond)
	}
	next := f.open()
	send(t, next, []byte("two"))
	expect(t, f.accept(), []byte("two"))
}
