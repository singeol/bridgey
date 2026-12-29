package main

import (
	"crypto/rand"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"golang.org/x/crypto/acme"
	"golang.org/x/crypto/acme/autocert"
)

var domainRE = regexp.MustCompile("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.])+[a-z]{2,63}$")
var tokenRE = regexp.MustCompile("^[a-f0-9]{64}$")

func validHost(domain string) bool {
	return len(domain) <= 253 && domainRE.MatchString(domain) && !strings.HasSuffix(domain, ".local") && !strings.HasSuffix(domain, ".localhost")
}

func secretFile(dir string, rotate bool) (string, error) {
	path := filepath.Join(dir, "access")
	previous, err := os.ReadFile(path)
	if err == nil && !rotate {
		if !tokenRE.Match(previous) {
			return "", errors.New("invalid access file")
		}
		return string(previous), nil
	}
	if err != nil && !os.IsNotExist(err) {
		return "", err
	}
	key := make([]byte, 32)
	if _, err := rand.Read(key); err != nil {
		return "", err
	}
	value := hex.EncodeToString(key)
	tmp, err := os.CreateTemp(dir, ".access-")
	if err != nil {
		return "", err
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.WriteString(value)
	closeErr := tmp.Close()
	if err != nil {
		return "", err
	}
	if closeErr != nil {
		return "", closeErr
	}
	if err = os.Rename(tmp.Name(), path); err != nil {
		return "", err
	}
	return value, nil
}

func main() {
	domain := strings.ToLower(strings.TrimSpace(os.Getenv("RELAY_DOMAIN")))
	if !validHost(domain) {
		log.Fatal("Set RELAY_DOMAIN to a public DNS name without a scheme, port or path")
	}
	dir := os.Getenv("RELAY_DATA")
	if dir == "" {
		dir = "/data"
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		log.Fatal(err)
	}
	cmd := "serve"
	if len(os.Args) > 1 {
		cmd = os.Args[1]
	}
	if cmd != "serve" && cmd != "code" && cmd != "rotate" {
		log.Fatal("Expected serve, code or rotate")
	}
	if cmd == "code" {
		// Only the server creates the first secret. Compose may start the
		// helper before the server has finished its atomic rename.
		for attempt := 0; attempt < 30; attempt++ {
			key, err := os.ReadFile(filepath.Join(dir, "access"))
			if err == nil && tokenRE.Match(key) {
				fmt.Printf("bridgey1:%s:%s\n", domain, key)
				return
			}
			if !os.IsNotExist(err) {
				break
			}
			time.Sleep(100 * time.Millisecond)
		}
		log.Fatal("Cannot read the server access code. Check the relay logs and volume.")
	}
	key, err := secretFile(dir, cmd == "rotate")
	if err != nil {
		log.Fatal(err)
	}
	if cmd == "rotate" {
		fmt.Printf("bridgey1:%s:%s\n", domain, key)
		return
	}

	mgr := autocert.Manager{
		Prompt:     autocert.AcceptTOS,
		Cache:      autocert.DirCache(filepath.Join(dir, "certificates")),
		HostPolicy: autocert.HostWhitelist(domain),
	}
	config := mgr.TLSConfig()
	config.MinVersion = tls.VersionTLS12
	config.NextProtos = []string{acme.ALPNProto}
	listener, err := tls.Listen("tcp", ":8443", config)
	if err != nil {
		log.Fatal(err)
	}
	service := &bridge{secret: key, timeout: 25 * time.Second}
	log.Print("Bridgey relay listening on TLS port 8443")
	log.Fatal(service.serve(listener))
}
