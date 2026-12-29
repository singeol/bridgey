package main

import (
	"bufio"
	"crypto/subtle"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"sync"
	"time"
)

// Each installation serves one phone and one Mac. Neither endpoint can ask
// the server to open an outbound socket, resolve a peer or store a message.
type bridge struct {
	secret  string
	timeout time.Duration
	mu      sync.Mutex
	waiting *endpoint
	active  bool
}

type endpoint struct {
	conn    net.Conn
	role    string
	matched chan struct{}
}

func (b *bridge) serve(l net.Listener) error {
	// Limit unauthenticated connections before the TLS handshake.
	slots := make(chan struct{}, 32)
	for {
		conn, err := l.Accept()
		if err != nil {
			return err
		}
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				b.handle(conn)
			}()
		default:
			conn.Close()
		}
	}
}

func (b *bridge) handle(c net.Conn) {
	// Ownership transfers to the matching goroutine once matched is closed.
	if t, ok := c.(*tls.Conn); ok {
		// The first handshake may trigger certificate issuance.
		_ = c.SetDeadline(time.Now().Add(30 * time.Second))
		if err := t.Handshake(); err != nil {
			c.Close()
			return
		}
	}
	_ = c.SetDeadline(time.Now().Add(10 * time.Second))
	var role string
	// Exactly one 76-byte preface. Both credentials and peer data stay out of logs.
	buf := make([]byte, len("BRIDGEY1 M ")+64+1)
	if _, err := io.ReadFull(c, buf); err != nil || len(b.secret) != 64 ||
		subtle.ConstantTimeCompare(buf[11:75], []byte(b.secret)) != 1 || buf[75] != '\n' {
		c.Close()
		return
	}
	switch string(buf[:11]) {
	case "BRIDGEY1 M ":
		role = "mac"
	case "BRIDGEY1 A ":
		role = "android"
	default:
		c.Close()
		return
	}

	b.mu.Lock()
	if b.active || b.waiting != nil && b.waiting.role == role {
		b.mu.Unlock()
		c.Close()
		return
	}
	first := b.waiting
	if first == nil {
		waiter := &endpoint{c, role, make(chan struct{})}
		b.waiting = waiter
		b.mu.Unlock()
		timer := time.NewTimer(b.timeout)
		defer timer.Stop()
		select {
		case <-waiter.matched:
		case <-timer.C:
			b.mu.Lock()
			if b.waiting == waiter {
				b.waiting = nil
				c.Close()
			}
			b.mu.Unlock()
		}
		return
	}
	b.waiting = nil
	b.active = true
	close(first.matched)
	b.mu.Unlock()
	defer func() { b.mu.Lock(); b.active = false; b.mu.Unlock() }()
	pair(first.conn, c)
}

func pair(a, b net.Conn) {
	defer a.Close()
	defer b.Close()
	for _, c := range []net.Conn{a, b} {
		_ = c.SetDeadline(time.Now().Add(5 * time.Second))
		if _, err := io.WriteString(c, "OK\n"); err != nil {
			return
		}
	}
	done := make(chan struct{}, 2)
	copyFrames := func(dst, src net.Conn) {
		defer func() { done <- struct{}{} }()
		_ = forward(dst, src)
	}
	go copyFrames(a, b)
	go copyFrames(b, a)
	<-done
	// Stop both directions on the first disconnect. No frame or queue lives
	// longer than this authenticated pair.
	_ = a.Close()
	_ = b.Close()
	<-done
}

func forward(dst, src net.Conn) error {
	reader := bufio.NewReaderSize(src, 96*1024)
	for {
		_ = src.SetReadDeadline(time.Now().Add(90 * time.Second))
		data, err := reader.ReadSlice('\n')
		if err != nil {
			return err
		}
		if len(data) < 2 {
			return errors.New("empty frame")
		}
		_ = dst.SetWriteDeadline(time.Now().Add(10 * time.Second))
		if _, err = dst.Write(data); err != nil {
			return err
		}
	}
}
