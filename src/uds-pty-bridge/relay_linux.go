package main

import (
	"context"
	"fmt"
	"time"

	"golang.org/x/sys/unix"
)

const (
	stallTimeout    = 2 * time.Second
	deliveryTimeout = 10 * time.Second
	pollInterval    = 100 * time.Millisecond
)

type endpoint struct {
	fd       int
	name     string
	buf      [4096]byte
	pending  []byte
	deadline time.Time
	expires  time.Time
}

func transient(err error) bool { return err == unix.EINTR || err == unix.EAGAIN }

// Each endpoint owns one outbound block. Pause reads from its peer
// until that block is delivered, independently of the reverse direction.
func (s *session) relay(ctx context.Context, master int) error {
	nextCheck := time.Now().Add(time.Second)
	ends := [2]endpoint{{fd: master, name: "PTY"}, {fd: s.fd, name: "socket"}}
	var fds [2]unix.PollFd
	for ctx.Err() == nil {
		for i := range ends {
			e, peer := &ends[i], &ends[1-i]
			f := unix.PollFd{Fd: int32(e.fd)}
			if len(e.pending) > 0 {
				if time.Now().After(e.deadline) {
					return fmt.Errorf("write %s: %w", e.name, unix.ETIMEDOUT)
				}
				f.Events |= unix.POLLOUT
			}
			if len(peer.pending) == 0 {
				f.Events |= unix.POLLIN
			}
			// Ignore unconditional HUP while the peer drains the final block.
			if f.Events == 0 {
				f.Fd = -1
			}
			fds[i] = f
		}
		if _, err := unix.Poll(fds[:], int(pollInterval/time.Millisecond)); err != nil {
			if err == unix.EINTR {
				continue
			}
			return fmt.Errorf("poll: %w", err)
		}
		// Revalidate the path on traffic and once a second during idle.
		// Leave an already hung-up stream to drain its final bytes.
		events := fds[1].Revents
		if events&unix.POLLHUP == 0 && (events != 0 || time.Now().After(nextCheck)) {
			if err := s.verify(); err != nil {
				return err
			}
			nextCheck = time.Now().Add(time.Second)
		}
		for i, f := range fds {
			e, peer := &ends[i], &ends[1-i]
			err := e.transfer(f.Revents, peer)
			// A local close ends only this session. Backend loss must restart
			// the client so it reinitializes its protocol state.
			if i == 0 && (err == unix.EIO || err == unix.ECONNRESET) {
				return nil
			}
			if err != nil {
				return fmt.Errorf("%s: %w", e.name, err)
			}
		}
	}
	return nil
}

func (e *endpoint) transfer(events int16, peer *endpoint) error {
	if events&unix.POLLNVAL != 0 {
		return unix.EBADF
	}
	if events&unix.POLLIN != 0 {
		n, err := unix.Read(e.fd, peer.buf[:])
		switch {
		case n > 0:
			peer.pending = peer.buf[:n]
			now := time.Now()
			peer.deadline = now.Add(stallTimeout)
			peer.expires = now.Add(deliveryTimeout)
		case err == nil:
			return unix.ECONNRESET
		case !transient(err):
			return err
		}
	}
	if events&(unix.POLLHUP|unix.POLLERR) != 0 {
		if len(peer.pending) == 0 {
			return unix.ECONNRESET
		}
		// HUP may accompany readable data. Drain it before accepting EOF.
		e.pending = nil
		return nil
	}
	if events&unix.POLLOUT != 0 && len(e.pending) > 0 {
		n, err := unix.Write(e.fd, e.pending)
		if transient(err) {
			return nil
		}
		if err != nil {
			return err
		}
		if n == 0 {
			return unix.EIO
		}
		e.pending = e.pending[n:]
		e.deadline = time.Now().Add(stallTimeout)
		if e.deadline.After(e.expires) {
			e.deadline = e.expires
		}
	}
	return nil
}
