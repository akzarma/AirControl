package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"errors"
	"math/big"
	"os"
	"path/filepath"
	"time"
)

// Short-lived transport certificates, independent of the Mac's pairing key,
// LAN address, public DNS and system trust store. Only public hashes leave
// the Mac. A phone refreshes its rolling window in authenticated state.
const period = 12 * 24 * time.Hour
const window = 160

func localKey(dir string) (*ecdsa.PrivateKey, error) {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	path := filepath.Join(dir, "WiFi.key")
	b, err := os.ReadFile(path)
	if err == nil {
		return x509.ParseECPrivateKey(b)
	}
	if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	der, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		return nil, err
	}
	f, err := os.CreateTemp(dir, ".new-*")
	if err != nil {
		return nil, err
	}
	defer os.Remove(f.Name())
	_, writeErr := f.Write(der)
	if err = f.Close(); err != nil {
		return nil, err
	}
	if writeErr != nil {
		return nil, writeErr
	}
	// Do not replace a key created concurrently during a fast restart.
	if err = os.Link(f.Name(), path); err != nil {
		if errors.Is(err, os.ErrExist) {
			return localKey(dir)
		}
		return nil, err
	}
	return key, nil
}

func slot(now time.Time) int64 { return now.Unix() / int64(period/time.Second) }

func certificate(key *ecdsa.PrivateKey, name string, index int64) ([]byte, error) {
	start := time.Unix(index*int64(period/time.Second), 0).UTC()
	spec := &x509.Certificate{
		SerialNumber: big.NewInt(index + 1), Subject: pkix.Name{CommonName: name},
		DNSNames: []string{name}, NotBefore: start.Add(-12 * time.Hour), NotAfter: start.Add(period + 12*time.Hour),
		BasicConstraintsValid: true, KeyUsage: x509.KeyUsageDigitalSignature,
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	// Go's nil randomness selects deterministic ECDSA (RFC 6979). A restart
	// or DHCP change must produce the same DER for a given time slot.
	return x509.CreateCertificate(nil, spec, spec, key.Public(), key)
}

type pins struct {
	First  int64
	Hashes string
}

func schedule(key *ecdsa.PrivateKey, name string, first int64) (tls.Certificate, pins, error) {
	var hashes []byte
	var leaf tls.Certificate
	for i := range int64(window) {
		der, err := certificate(key, name, first+i)
		if err != nil {
			return leaf, pins{}, err
		}
		if i == 0 {
			leaf = tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
		}
		digest := sha256.Sum256(der)
		hashes = append(hashes, digest[:]...)
	}
	return leaf, pins{first, base64.StdEncoding.EncodeToString(hashes)}, nil
}
