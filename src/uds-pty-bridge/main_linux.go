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
		fd, err := p.connect(ctx, path)
		if err != nil {
			return fmt.Errorf("connect %s: %w", path, err)
		}
		err = relay(ctx, p.master, fd)
		unix.Close(fd)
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

// Defer connection until a serial consumer opens the slave. Recheck on
// every retry so an absent backend cannot leave a phantom session behind.
func (p *pty) connect(ctx context.Context, path string) (int, error) {
	var deadline time.Time
	for {
		ready, err := p.opened()
		if err != nil {
			return -1, err
		}
		delay := openInterval
		if ready {
			if deadline.IsZero() {
				deadline = time.Now().Add(connectTimeout)
			}
			fd, err := unix.Socket(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_NONBLOCK|unix.SOCK_CLOEXEC, 0)
			if err != nil {
				return -1, err
			}
			err = unix.Connect(fd, &unix.SockaddrUnix{Name: path})
			if err == nil {
				return fd, nil
			}
			unix.Close(fd)
			switch err {
			case unix.ENOENT, unix.ECONNREFUSED, unix.EAGAIN, unix.EINTR:
			default:
				return -1, err
			}
			if time.Now().After(deadline) {
				return -1, fmt.Errorf("timeout: %w", err)
			}
			delay = retryInterval
		} else if !deadline.IsZero() {
			if err := p.reset(); err != nil {
				return -1, err
			}
			deadline = time.Time{}
		}
		select {
		case <-ctx.Done():
			return -1, ctx.Err()
		case <-time.After(delay):
		}
	}
}
