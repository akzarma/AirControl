package main

import (
	"bytes"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"net/http"
	"testing"
	"time"
)

func TestSavedFingerprint(t *testing.T) {
	dir := t.TempDir()
	const name = "aircontrol-b8187ac788beed00fa55.local"
	k, err := localKey(dir)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	leaf, route, err := schedule(k, name, slot(now))
	if err != nil {
		t.Fatal(err)
	}
	c, err := x509.ParseCertificate(leaf.Certificate[0])
	if err != nil || now.Before(c.NotBefore) || now.After(c.NotAfter) || c.NotAfter.Sub(c.NotBefore) > 14*24*time.Hour || c.VerifyHostname(name) != nil {
		t.Fatal("invalid certificate", err)
	}
	b, err := base64.StdEncoding.DecodeString(route.Hashes)
	if err != nil || len(b) != window*32 {
		t.Fatal("wrong schedule length")
	}
	reopened, err := localKey(dir)
	if err != nil {
		t.Fatal(err)
	}
	for _, n := range []int{0, 1, 18, window - 1} {
		der, err := certificate(reopened, name, route.First+int64(n))
		sum := sha256.Sum256(der)
		if err != nil || !bytes.Equal(sum[:], b[32*n:32*n+32]) {
			t.Fatalf("pin changed for period %d", n)
		}
	}
	other, err := localKey(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	der, err := certificate(other, name, route.First)
	if err != nil || bytes.Equal(der, leaf.Certificate[0]) {
		t.Fatal("unrelated Mac has same certificate")
	}
}
func TestScope(t *testing.T) {
	for _, ip := range []string{"127.0.0.1", "100.64.0.1", "0.0.0.0", "::1", "203.0.113.2"} {
		if _, ok := network(ip, 0xffffff00); ok {
			t.Error(ip)
		}
	}
	for _, mask := range []uint32{0, 0xf0ffff00} {
		if _, ok := network("192.168.1.3", mask); ok {
			t.Error(mask)
		}
	}
	if _, ok := network("192.168.28.53", 0xffffff00); !ok {
		t.Error("private LAN rejected")
	}
	r := &http.Request{Header: http.Header{}}
	for _, o := range []string{"https://my-mac.local:8428", "https://mac.example.ts.net:8430", "https://demo.lancert.dev:8429"} {
		r.Header.Set("Origin", o)
		if !validOrigin(r) {
			t.Error(o)
		}
		r.Header.Add("Origin", o)
		if validOrigin(r) {
			t.Error("ambiguous origin")
		}
	}
	for _, o := range []string{"", "http://test.local:8428", "https://test.local:8428/abc", "https://test.local.example.org:8428", "https://host.lancert.dev:8431"} {
		r.Header.Set("Origin", o)
		if validOrigin(r) {
			t.Error(o)
		}
	}
	for _, raw := range [][]byte{{0, 0, 0, 0}, {255, 255, 255, 255}, {0, 0, 0, 3, '1'}} {
		if _, err := readFrame(bytes.NewReader(raw), 12288); err == nil {
			t.Error("invalid length accepted")
		}
	}
}
