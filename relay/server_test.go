package main

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"io"
	"net"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestKeys(t *testing.T) {
	dir := t.TempDir()
	initial, e := secretFile(dir, false)
	if e != nil || !tokenRE.MatchString(initial) {
		t.Fatal("setup failed", e)
	}
	if saved, e := secretFile(dir, false); e != nil || saved != initial {
		t.Fatal("restart changed key")
	}
	if rotated, e := secretFile(dir, true); e != nil || rotated == initial {
		t.Fatal("rotation failed")
	}
	f := filepath.Join(dir, "access")
	if info, e := os.Stat(f); e != nil || info.Mode().Perm()&0077 != 0 {
		t.Fatal("permissions")
	}
	if err := os.WriteFile(f, []byte("bad"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, e := secretFile(dir, false); e == nil {
		t.Fatal("corrupt key silently accepted")
	}
}

func TestDomain(t *testing.T) {
	for _, s := range []string{"", "localhost", "name.local", "home.localhost", "10.0.0.1", "https://host.example", "bad.example/path", "bad.example:443", "bad..org", "-abc.com", "ab-.com"} {
		if validHost(s) {
			t.Error(s)
		}
	}
	if !validHost("relay-1.example.org") {
		t.Error("valid name")
	}
}

func dialer(t *testing.T, wait time.Duration) func(string, string) net.Conn {
	t.Helper()
	fixture := httptest.NewTLSServer(nil)
	defer fixture.Close()
	pool := x509.NewCertPool()
	pool.AddCert(fixture.Certificate())
	l, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: fixture.TLS.Certificates, MinVersion: tls.VersionTLS12})
	if err != nil {
		t.Fatal(err)
	}
	b := &bridge{secret: strings.Repeat("a", 64), timeout: wait}
	go b.serve(l)
	t.Cleanup(func() { l.Close() })
	return func(role, pass string) net.Conn {
		t.Helper()
		c, err := tls.Dial("tcp", l.Addr().String(), &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12})
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { c.Close() })
		c.SetDeadline(time.Now().Add(4 * time.Second))
		if _, err := io.WriteString(c, "BRIDGEY1 "+role+" "+strings.Repeat(pass, 64)+"\n"); err != nil {
			t.Fatal(err)
		}
		return c
	}
}
func expect(t *testing.T, c net.Conn, want string) {
	t.Helper()
	buf := make([]byte, len(want))
	if _, err := io.ReadFull(c, buf); err != nil || string(buf) != want {
		t.Fatalf("unexpected frame %q %v", buf, err)
	}
}
func closed(t *testing.T, c net.Conn) {
	t.Helper()
	_, e := c.Read(make([]byte, 1))
	if timeout, ok := e.(net.Error); e == nil || ok && timeout.Timeout() {
		t.Fatalf("expected closure, got %v", e)
	}
}
func TestLivePair(t *testing.T) {
	dial := dialer(t, 3*time.Second)
	closed(t, dial("A", "b"))
	closed(t, dial("X", "a"))
	a := dial("A", "a")
	m := dial("M", "a")
	expect(t, a, "OK\n")
	expect(t, m, "OK\n")
	closed(t, dial("A", "a"))
	io.WriteString(a, "first\nsec")
	io.WriteString(a, "ond\n")
	expect(t, m, "first\nsecond\n")
	io.WriteString(m, "from-mac\n")
	expect(t, a, "from-mac\n")
	a.Close()
	closed(t, m)
}

func TestFullSizeFramesBothWays(t *testing.T) {
	dial := dialer(t, 3*time.Second)
	a, m := dial("A", "a"), dial("M", "a")
	expect(t, a, "OK\n")
	expect(t, m, "OK\n")
	// Largest native frame, nonce and authentication tag inside the TLS stream.
	for _, pair := range [][2]net.Conn{{a, m}, {m, a}} {
		frame := base64.StdEncoding.EncodeToString(make([]byte, 65536+12+16)) + "\n"
		for _, part := range []string{frame[:4095], frame[4095:] + "next\n"} {
			if _, err := io.WriteString(pair[0], part); err != nil {
				t.Fatal(err)
			}
		}
		expect(t, pair[1], frame+"next\n")
	}
}

func TestOrphanExpires(t *testing.T) {
	dial := dialer(t, 80*time.Millisecond)
	closed(t, dial("M", "a"))
}
func TestOversizeClosesBoth(t *testing.T) {
	dial := dialer(t, 3*time.Second)
	m := dial("M", "a")
	a := dial("A", "a")
	expect(t, a, "OK\n")
	expect(t, m, "OK\n")
	io.WriteString(m, strings.Repeat("x", 96*1024))
	closed(t, a)
	closed(t, m)
}
