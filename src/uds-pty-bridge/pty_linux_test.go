package main

import (
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

func TestCloseBeforeConnect(t *testing.T) {
	p, err := newPTY()
	if err != nil {
		t.Fatal(err)
	}
	defer unix.Close(p.master)
	client, err := unix.Open(p.name, ttyFlags, 0)
	if err != nil {
		t.Fatal(err)
	}
	_, err = unix.Write(client, []byte("abandoned"))
	unix.Close(client)
	if err != nil {
		t.Fatal(err)
	}
	if open, err := p.opened(); err != nil || open {
		t.Fatalf("closed PTY reported open=%t err=%v", open, err)
	}
	next, err := unix.Open(p.name, ttyFlags, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer unix.Close(next)
	if _, err = unix.Read(p.master, make([]byte, 32)); err != unix.EAGAIN {
		t.Fatalf("stale command after reopen: %v", err)
	}
}

// A large nonblocking write should leave the remainder queued and
// renew the stall deadline only when the destination makes progress.
func TestPartialWrite(t *testing.T) {
	fds, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_NONBLOCK, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer unix.Close(fds[0])
	defer unix.Close(fds[1])
	if err = unix.SetsockoptInt(fds[0], unix.SOL_SOCKET, unix.SO_SNDBUF, 4096); err != nil {
		t.Fatal(err)
	}
	data := payload(1024 * 1024)
	e := endpoint{fd: fds[0], pending: data, expires: time.Now().Add(deliveryTimeout)}
	if err = e.transfer(unix.POLLOUT, &endpoint{}); err != nil {
		t.Fatal(err)
	}
	if len(e.pending) == 0 || len(e.pending) == len(data) || !e.deadline.After(time.Now()) {
		t.Fatal("expected partial progress")
	}
	before := e.deadline
	if err = e.transfer(unix.POLLOUT, &endpoint{}); err != nil {
		t.Fatal(err)
	}
	if e.deadline != before {
		t.Fatal("blocked write extended deadline")
	}
	// Simulate slow progress close to the hard delivery deadline.
	if _, err = unix.Read(fds[1], data); err != nil {
		t.Fatal(err)
	}
	e.expires = time.Now().Add(stallTimeout / 2)
	if err = e.transfer(unix.POLLOUT, &endpoint{}); err != nil {
		t.Fatal(err)
	}
	if e.deadline != e.expires {
		t.Fatal("partial write extended absolute deadline")
	}
}
