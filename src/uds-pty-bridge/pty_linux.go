package main

import (
	"context"
	"fmt"
	"time"

	"golang.org/x/sys/unix"
)

type pty struct {
	master int
	name   string
	raw    unix.Termios
}

const ttyFlags = unix.O_RDWR | unix.O_NOCTTY | unix.O_NONBLOCK | unix.O_CLOEXEC

func newPTY() (*pty, error) {
	fd, err := unix.Open("/dev/ptmx", ttyFlags, 0)
	if err != nil {
		return nil, err
	}
	p := &pty{master: fd}
	if err = p.configure(); err != nil {
		unix.Close(fd)
		return nil, err
	}
	return p, nil
}

func (p *pty) configure() error {
	n, err := unix.IoctlGetInt(p.master, unix.TIOCGPTN)
	if err != nil {
		return err
	}
	if err = unix.IoctlSetPointerInt(p.master, unix.TIOCSPTLCK, 0); err != nil {
		return err
	}
	p.name = fmt.Sprintf("/dev/pts/%d", n)
	fd, err := unix.Open(p.name, ttyFlags, 0)
	if err != nil {
		return err
	}
	defer unix.Close(fd)
	t, err := unix.IoctlGetTermios(fd, unix.TCGETS)
	if err != nil {
		return err
	}
	// Equivalent to cfmakeraw. No echo, byte translation or flow control.
	t.Iflag &^= unix.IGNBRK | unix.BRKINT | unix.PARMRK | unix.ISTRIP | unix.INLCR | unix.IGNCR | unix.ICRNL | unix.IXON
	t.Oflag &^= unix.OPOST
	t.Lflag &^= unix.ECHO | unix.ECHONL | unix.ICANON | unix.ISIG | unix.IEXTEN
	t.Cflag = t.Cflag&^(unix.CSIZE|unix.PARENB) | unix.CS8
	t.Cc[unix.VMIN], t.Cc[unix.VTIME] = 1, 0
	p.raw = *t
	if err = unix.IoctlSetTermios(fd, unix.TCSETS, t); err != nil {
		return err
	}
	return unix.Fchmod(fd, 0660)
}

func (p *pty) opened() (bool, error) {
	fds := []unix.PollFd{{Fd: int32(p.master), Events: unix.POLLIN}}
	for {
		_, err := unix.Poll(fds, 0)
		if err == unix.EINTR {
			continue
		}
		events := fds[0].Revents
		if events&unix.POLLNVAL != 0 {
			return false, unix.EBADF
		}
		// A consumer can write and disappear while the socket is down.
		// Never start a new backend session for its queued commands.
		if events&unix.POLLHUP != 0 && events&unix.POLLIN != 0 {
			return false, unix.IoctlSetInt(p.master, unix.TCFLSH, unix.TCIFLUSH)
		}
		return events&unix.POLLHUP == 0, err
	}
}

// Restore the original mode and flush stale input between clients.
func (p *pty) reset() error {
	fd, err := unix.Open(p.name, ttyFlags, 0)
	if err != nil {
		return err
	}
	defer unix.Close(fd)
	return unix.IoctlSetTermios(fd, unix.TCSETSF, &p.raw)
}

// Closing the master discards unread slave input. Give the client a
// bounded chance to consume the final bytes after backend EOF.
func (p *pty) drain(ctx context.Context) {
	fd, err := unix.Open(p.name, unix.O_RDONLY|unix.O_NONBLOCK|unix.O_NOCTTY|unix.O_CLOEXEC, 0)
	if err != nil {
		return
	}
	defer unix.Close(fd)
	deadline := time.Now().Add(stallTimeout)
	for time.Now().Before(deadline) {
		select {
		case <-ctx.Done():
			return
		case <-time.After(10 * time.Millisecond):
		}
		n, err := unix.IoctlGetInt(fd, unix.TIOCINQ)
		if err != nil || n == 0 {
			return
		}
	}
}
