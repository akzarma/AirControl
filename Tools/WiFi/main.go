// AirControl Wi-Fi runs only for the lifetime of the Mac's LAN listener.
// It speaks WebTransport on the active private address. All authorization
// and command processing remain inside the signed Mac app.
package main

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/json"
	"io"
	"log"
	"math/bits"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"os/signal"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/http3"
	wt "github.com/quic-go/webtransport-go"
)

type config struct {
	IP, Name, Bonjour, Secret, Dir string
	Mask                           uint32
	Port                           uint16
}

func main() {
	log.SetOutput(io.Discard)
	reader := bufio.NewReader(os.Stdin)
	line, err := reader.ReadBytes('\n')
	var cfg config
	if err != nil || json.Unmarshal(line, &cfg) != nil || cfg.Port == 0 || len(cfg.Secret) != 32 || cfg.Dir == "" ||
		!strings.HasSuffix(cfg.Name, ".local") {
		return
	}
	prefix, ok := network(cfg.IP, cfg.Mask)
	if !ok {
		return
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go func() { io.Copy(io.Discard, reader); stop() }()
	run(ctx, cfg, prefix)
}

func network(ip string, mask uint32) (netip.Prefix, bool) {
	addr, err := netip.ParseAddr(ip)
	n := bits.OnesCount32(mask)
	if err != nil || !addr.Is4() || !addr.IsPrivate() || n == 0 || mask != ^uint32(0)<<(32-n) {
		return netip.Prefix{}, false
	}
	return netip.PrefixFrom(addr, n).Masked(), true
}

// Filter before QUIC dispatch, including packets after an address migration.
type localPackets struct {
	net.PacketConn
	subnet netip.Prefix
}

func (p localPackets) ReadFrom(b []byte) (int, net.Addr, error) {
	for {
		n, peer, err := p.PacketConn.ReadFrom(b)
		if err != nil {
			return n, peer, err
		}
		if a, ok := peer.(*net.UDPAddr); ok {
			ip := a.AddrPort().Addr().Unmap()
			if ip.IsPrivate() && p.subnet.Contains(ip) {
				return n, peer, nil
			}
		}
	}
}

func validOrigin(r *http.Request) bool {
	if len(r.Header.Values("Origin")) != 1 {
		return false
	}
	raw := r.Header.Get("Origin")
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || raw != "https://"+u.Host {
		return false
	}
	// The Mac checks the exact saved installation origin before serving a
	// single byte. This first check also rejects malformed origins.
	name := u.Hostname()
	switch u.Port() {
	case "8428":
		return strings.HasSuffix(name, ".local")
	case "8429":
		return strings.HasSuffix(name, ".lancert.dev")
	case "8430":
		return strings.HasSuffix(name, ".ts.net")
	}
	return false
}

func run(ctx context.Context, cfg config, subnet netip.Prefix) {
	key, err := localKey(cfg.Dir)
	if err != nil {
		return
	}
	first := slot(time.Now())
	leaf, public, err := schedule(key, cfg.Name, first)
	if err != nil {
		return
	}
	sock, err := net.ListenPacket("udp4", net.JoinHostPort(cfg.IP, "8431"))
	if err != nil {
		return
	}
	defer sock.Close()
	var cert atomic.Pointer[tls.Certificate]
	cert.Store(&leaf)
	server := wt.Server{
		H3: &http3.Server{
			TLSConfig:      &tls.Config{NextProtos: []string{"h3"}, GetCertificate: func(*tls.ClientHelloInfo) (*tls.Certificate, error) { return cert.Load(), nil }},
			QUICConfig:     &quic.Config{HandshakeIdleTimeout: 4 * time.Second, MaxIdleTimeout: 22 * time.Second, MaxIncomingStreams: 24, MaxIncomingUniStreams: 6},
			MaxHeaderBytes: 8192,
		}, CheckOrigin: validOrigin,
	}
	sessions := make(chan struct{}, 12)
	server.H3.Handler = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "CONNECT" || r.URL.RequestURI() != "/wifi" ||
			(r.Host != cfg.Name+":8431" && r.Host != cfg.Bonjour+":8431") {
			w.WriteHeader(403)
			return
		}
		select {
		case sessions <- struct{}{}:
			defer func() { <-sessions }()
		default:
			w.WriteHeader(429)
			return
		}
		session, err := server.Upgrade(w, r)
		if err != nil {
			return
		}
		defer session.CloseWithError(0, "")
		peer, _, err := net.SplitHostPort(r.RemoteAddr)
		if err != nil {
			return
		}
		route := newBridge(cfg, r.Header.Get("Origin"), peer)
		for {
			stream, err := session.AcceptStream(session.Context())
			if err != nil {
				return
			}
			go route.serve(session.Context(), stream)
		}
	})
	done := make(chan struct{})
	go func() { defer close(done); server.Serve(localPackets{sock, subnet}) }()
	defer server.Close()
	out := json.NewEncoder(os.Stdout)
	if out.Encode(public) != nil {
		return
	}
	tick := time.NewTicker(30 * time.Second)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-done:
			return
		case now := <-tick.C:
			if next := slot(now); next != first {
				current, roll, err := schedule(key, cfg.Name, next)
				if err != nil {
					return
				}
				cert.Store(&current)
				first = next
				if out.Encode(roll) != nil {
					return
				}
			}
		}
	}
}
