// AirControl Away runs as a child of the signed Mac app. Its only upstream
// is the app's temporary, authenticated loopback listener.
package main

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"os"
	"os/signal"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/net/tsaddr"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

const port = "8430"

type config struct {
	Mode, Dir, Name, Secret, Binding string
	Port                             uint16
}

func event(status, value string) {
	line, _ := json.Marshal(map[string]string{"status": status, "value": value})
	fmt.Println(string(line))
}

func main() {
	log.SetOutput(io.Discard)
	in := bufio.NewReader(os.Stdin)
	line, err := in.ReadBytes('\n')
	var cfg config
	if err != nil || json.Unmarshal(line, &cfg) != nil || len(cfg.Secret) != 32 || cfg.Port == 0 {
		return
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	// If the parent disappears, never leave a detached remote listener.
	go func() { io.Copy(io.Discard, in); cancel() }()
	if code := run(ctx, cfg); ctx.Err() == nil {
		event(code, "")
	}
}

func signIn(ctx context.Context, s *tsnet.Server, client *local.Client) error {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	ready := make(chan error, 1)
	go func() { _, err := s.Up(ctx); ready <- err }()
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	last := ""
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case err := <-ready:
			return err
		case <-tick.C:
			st, err := client.StatusWithoutPeers(ctx)
			if err == nil && st.AuthURL != "" && st.AuthURL != last {
				last = st.AuthURL
				event("login", last)
			}
		}
	}
}

type identity struct {
	host   string
	node   tailcfg.StableNodeID
	owner  tailcfg.UserID
	v4, v6 netip.Addr
}

func snapshot(ctx context.Context, client *local.Client) (identity, string) {
	ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	st, err := client.StatusWithoutPeers(ctx)
	if err != nil || st == nil || st.BackendState != "Running" || st.Self == nil {
		return identity{}, "offline"
	}
	return current(st)
}

func current(s *ipnstate.Status) (identity, string) {
	name := strings.TrimSuffix(s.Self.DNSName, ".")
	if s.CurrentTailnet == nil || !s.CurrentTailnet.MagicDNSEnabled ||
		!strings.HasSuffix(name, ".ts.net") || !slices.Contains(s.CertDomains, name) {
		return identity{}, "https"
	}
	if s.Self.UserID == 0 || s.Self.ID == "" {
		return identity{}, "owner"
	}
	id := identity{host: name, node: s.Self.ID, owner: s.Self.UserID}
	id.v4, id.v6 = privateIPs(s.Self.TailscaleIPs)
	if !id.v4.IsValid() && !id.v6.IsValid() {
		return identity{}, "offline"
	}
	return id, ""
}

// Bind only addresses assigned to this node, never a wildcard or a public
// interface. A phone can prefer a different IP family than the Mac.
func privateIPs(addrs []netip.Addr) (v4, v6 netip.Addr) {
	for _, ip := range addrs {
		if ip.Is4In6() || !tsaddr.IsTailscaleIP(ip) {
			continue
		}
		if ip.Is4() && !v4.IsValid() {
			v4 = ip
		} else if ip.Is6() && !v6.IsValid() {
			v6 = ip
		}
	}
	return
}

func (id identity) binding() string {
	return fmt.Sprintf("%s/%d", id.node, id.owner)
}

func run(ctx context.Context, cfg config) string {
	client := new(local.Client)
	var embedded *tsnet.Server
	switch cfg.Mode {
	case "embedded":
		if cfg.Dir == "" || os.MkdirAll(cfg.Dir, 0700) != nil || os.Chmod(cfg.Dir, 0700) != nil {
			return "storage"
		}
		quiet := func(string, ...any) {}
		embedded = &tsnet.Server{Dir: cfg.Dir, Hostname: cfg.Name, UserLogf: quiet, Logf: quiet}
		var err error
		client, err = embedded.LocalClient()
		if err != nil {
			return "start"
		}
		defer embedded.Close()
		if signIn(ctx, embedded, client) != nil {
			return "signin"
		}
	case "system":
	default:
		return "start"
	}
	id, problem := snapshot(ctx, client)
	if problem != "" {
		return problem
	}
	if cfg.Binding != "" && cfg.Binding != id.binding() {
		return "changed"
	}
	event("binding", id.binding())
	event("securing", "")
	certCtx, done := context.WithTimeout(ctx, 90*time.Second)
	pem, key, err := client.CertPair(certCtx, id.host)
	done()
	if err != nil {
		return "certificate"
	}
	if _, err := tls.X509KeyPair(pem, key); err != nil {
		return "certificate"
	}
	if fresh, code := snapshot(ctx, client); code != "" || fresh != id {
		return "offline"
	}
	var listeners []net.Listener
	if embedded != nil {
		if ln, err := embedded.Listen("tcp", ":"+port); err == nil {
			listeners = append(listeners, ln)
		}
	} else {
		for _, ip := range []netip.Addr{id.v4, id.v6} {
			if !ip.IsValid() {
				continue
			}
			family := "tcp4"
			if ip.Is6() {
				family = "tcp6"
			}
			if ln, err := net.Listen(family, net.JoinHostPort(ip.String(), port)); err == nil {
				listeners = append(listeners, ln)
			}
		}
	}
	if len(listeners) == 0 {
		return "busy"
	}
	tlsCfg := &tls.Config{
		MinVersion: tls.VersionTLS12, NextProtos: []string{"http/1.1"},
		GetCertificate: func(hello *tls.ClientHelloInfo) (*tls.Certificate, error) {
			if hello.ServerName != id.host {
				return nil, errors.New("unexpected name")
			}
			return client.GetCertificate(hello)
		},
	}
	srv := &http.Server{
		Handler: gateway(cfg, id, client.WhoIs), ReadHeaderTimeout: 8 * time.Second, IdleTimeout: 30 * time.Second,
		MaxHeaderBytes: 16 << 10, ErrorLog: log.New(io.Discard, "", 0),
	}
	defer srv.Close()
	errc := make(chan error, len(listeners))
	for _, ln := range listeners {
		go func() { errc <- srv.Serve(tls.NewListener(ln, tlsCfg)) }()
	}
	event("ready", id.host)
	tick := time.NewTicker(12 * time.Second)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return "stopped"
		case <-errc:
			return "start"
		case <-tick.C:
			fresh, code := snapshot(ctx, client)
			if code != "" {
				return code
			}
			if fresh != id {
				return "offline"
			}
		}
	}
}

type lookup func(context.Context, string) (*apitype.WhoIsResponse, error)

func owns(w *apitype.WhoIsResponse, owner tailcfg.UserID, peer netip.Addr) bool {
	if owner == 0 || w == nil || w.Node == nil || w.UserProfile == nil || w.Node.IsTagged() ||
		w.UserProfile.ID != owner || w.Node.User != owner {
		return false
	}
	for _, p := range w.Node.Addresses {
		if p.IsSingleIP() && p.Addr() == peer {
			return true
		}
	}
	return false
}

func gateway(cfg config, id identity, who lookup) http.Handler {
	authority := net.JoinHostPort(id.host, port)
	upstream := &url.URL{Scheme: "http", Host: net.JoinHostPort("127.0.0.1", strconv.Itoa(int(cfg.Port)))}
	proxy := &httputil.ReverseProxy{
		Rewrite: func(p *httputil.ProxyRequest) {
			p.SetURL(upstream)
			p.Out.Host = authority
			addr, _ := netip.ParseAddrPort(p.In.RemoteAddr)
			p.Out.Header.Set("X-AirControl-Bridge", cfg.Secret)
			p.Out.Header.Set("X-AirControl-Peer", addr.Addr().String())
		},
		Transport: &http.Transport{DisableCompression: true, DisableKeepAlives: true, ResponseHeaderTimeout: 6 * time.Second},
		ErrorLog:  log.New(io.Discard, "", 0),
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		peer, err := netip.ParseAddrPort(r.RemoteAddr)
		// Reject ambiguous origins before HTTP header normalization in the proxy.
		if err != nil || r.Host != authority || r.URL.IsAbs() || len(r.Header.Values("Origin")) > 1 ||
			r.ContentLength < 0 || r.ContentLength > 12288 || len(r.TransferEncoding) > 0 ||
			(r.Method != http.MethodGet && r.Method != http.MethodPost && r.Method != http.MethodOptions) {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
		owner, err := who(ctx, r.RemoteAddr)
		cancel()
		if err != nil || !owns(owner, id.owner, peer.Addr()) {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		proxy.ServeHTTP(w, r)
	})
}
