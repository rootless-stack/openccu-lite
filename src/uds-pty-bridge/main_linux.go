// uds-pty-bridge exposes a Unix stream socket as a raw Linux terminal.
package main

import (
	"context"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

const (
	connectTimeout = 30 * time.Second
	retryInterval  = 500 * time.Millisecond
	openInterval   = 20 * time.Millisecond
)

func main() {
	if len(os.Args) != 3 {
		fmt.Fprintln(os.Stderr, "Usage: uds-pty-bridge <unix-socket-path> <pty-symlink-path>")
		os.Exit(2)
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	err := run(ctx, os.Args[1], os.Args[2])
	interrupted := ctx.Err() != nil
	stop()
	if err != nil && !interrupted {
		fmt.Fprintln(os.Stderr, "uds-pty-bridge:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, path, link string) error {
	p, err := newPTY()
	if err != nil {
		return fmt.Errorf("create PTY: %w", err)
	}
	defer unix.Close(p.master)
	if err = os.Symlink(p.name, link); err != nil {
		return err
	}
	defer os.Remove(link)
	for ctx.Err() == nil {
		backend, err := p.connect(ctx, path)
		if err != nil {
			return fmt.Errorf("connect %s: %w", path, err)
		}
		err = backend.serve(ctx, p.master, link+".connected")
		unix.Close(backend.fd)
		if err != nil {
			p.drain(ctx)
			return fmt.Errorf("relay %s: %w", path, err)
		}
		if ctx.Err() != nil {
			break
		}
		if err = p.reset(); err != nil {
			return fmt.Errorf("reset PTY: %w", err)
		}
	}
	return nil
}

// Keep the identity of the filesystem entry. A connected stream can outlive
// the listener that used to own its pathname.
type session struct {
	fd       int
	path     string
	identity os.FileInfo
}

func (s *session) verify() error {
	current, err := os.Stat(s.path)
	if err != nil {
		return err
	}
	if !os.SameFile(s.identity, current) {
		return fmt.Errorf("socket replaced")
	}
	return nil
}

func (s *session) serve(ctx context.Context, master int, marker string) error {
	if err := s.verify(); err != nil {
		return err
	}
	// This file is in the launcher's private PTY directory. Publishing the
	// helper PID lets health checks reject stale markers after a crash.
	file, err := os.OpenFile(marker, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer os.Remove(marker)
	_, err = fmt.Fprint(file, os.Getpid())
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return s.relay(ctx, master)
}

func dial(path string) (*session, error) {
	identity, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	if identity.Mode()&os.ModeSocket == 0 {
		return nil, fmt.Errorf("expected a Unix socket")
	}
	fd, err := unix.Socket(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_NONBLOCK|unix.SOCK_CLOEXEC, 0)
	if err != nil {
		return nil, err
	}
	if err = unix.Connect(fd, &unix.SockaddrUnix{Name: path}); err != nil {
		unix.Close(fd)
		return nil, err
	}
	return &session{fd: fd, path: path, identity: identity}, nil
}

// Defer connection until a serial consumer opens the slave. Recheck on
// every retry so an absent backend cannot leave a phantom session behind.
func (p *pty) connect(ctx context.Context, path string) (*session, error) {
	var deadline time.Time
	for {
		ready, err := p.opened()
		if err != nil {
			return nil, err
		}
		delay := openInterval
		if ready {
			if deadline.IsZero() {
				deadline = time.Now().Add(connectTimeout)
			}
			backend, err := dial(path)
			if err == nil {
				return backend, nil
			}
			if !os.IsNotExist(err) && err != unix.ECONNREFUSED && !transient(err) {
				return nil, err
			}
			if time.Now().After(deadline) {
				return nil, fmt.Errorf("timeout: %w", err)
			}
			delay = retryInterval
		} else if !deadline.IsZero() {
			if err := p.reset(); err != nil {
				return nil, err
			}
			deadline = time.Time{}
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(delay):
		}
	}
}
