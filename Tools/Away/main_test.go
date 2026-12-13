package main

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/tailcfg"
	"testing"
)

func TestOwnerAndRoute(t *testing.T) {
	id := identity{host: "test.tail1.ts.net", owner: 17}
	ip := netip.MustParseAddr("100.100.1.1")
	var who *apitype.WhoIsResponse
	var failure error
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != id.host+":"+port || r.Header.Get("X-AirControl-Bridge") != "proof" ||
			r.Header.Get("X-AirControl-Peer") != ip.String() || r.Header.Get("Origin") != "https://a.lancert.dev:8429" {
			t.Error("incorrect headers")
		}
		io.WriteString(w, "ok")
	}))
	defer backend.Close()
	config := config{Secret: "proof", Port: netip.MustParseAddrPort(backend.Listener.Addr().String()).Port()}
	proxy := gateway(config, id, func(_ context.Context, addr string) (*apitype.WhoIsResponse, error) { return who, failure })
	for _, tc := range []string{"missing", "other-account", "wrong-node", "subnet", "tagged", "lookup-error", "wrong-host", "two-origins", "owner", "preflight"} {
		t.Run(tc, func(t *testing.T) {
			who = &apitype.WhoIsResponse{UserProfile: &tailcfg.UserProfile{ID: id.owner}, Node: &tailcfg.Node{User: id.owner, Addresses: []netip.Prefix{netip.PrefixFrom(ip, 32)}}}
			failure = nil
			r := httptest.NewRequest("POST", "/control", strings.NewReader("{}"))
			r.Host = id.host + ":" + port
			r.RemoteAddr = ip.String() + ":1234"
			r.Header.Set("Origin", "https://a.lancert.dev:8429")
			r.Header.Set("X-AirControl-Bridge", "client")
			r.Header.Set("X-AirControl-Peer", "127.0.0.1")
			want := http.StatusForbidden
			switch tc {
			case "missing":
				who = nil
			case "other-account":
				who.UserProfile.ID++
			case "wrong-node":
				who.Node.User++
			case "subnet":
				who.Node.Addresses = []netip.Prefix{netip.PrefixFrom(ip, 24)}
			case "tagged":
				who.Node.Tags = []string{"tag:server"}
			case "lookup-error":
				failure = errors.New("unavailable")
			case "wrong-host":
				r.Host = "other.tail1.ts.net:8430"
			case "two-origins":
				r.Header.Add("Origin", "https://example.org")
			case "owner":
				want = http.StatusOK
			case "preflight":
				r.Method = "OPTIONS"
				want = http.StatusOK
			}
			w := httptest.NewRecorder()
			proxy.ServeHTTP(w, r)
			if w.Code != want {
				t.Fatalf("code %d, expected %d", w.Code, want)
			}
		})
	}
}

func TestPrivateIPs(t *testing.T) {
	v4 := netip.MustParseAddr("100.64.11.23")
	v6 := netip.MustParseAddr("fd7a:115c:a1e0::cafe")
	other := []netip.Addr{
		netip.MustParseAddr("192.168.1.2"), netip.MustParseAddr("::"),
		netip.MustParseAddr("::ffff:100.64.11.23"), netip.MustParseAddr("2001:db8::1"),
		netip.MustParseAddr("fdff::1"), netip.MustParseAddr("0.0.0.0"),
	}
	if a, b := privateIPs(other); a.IsValid() || b.IsValid() {
		t.Fatal("selected a non-Tailscale address")
	}
	if a, b := privateIPs(append(other, v6, v4)); a != v4 || b != v6 {
		t.Fatal("lost a private address")
	}
	if a, b := privateIPs([]netip.Addr{v6}); a.IsValid() || b != v6 {
		t.Fatal("IPv6-only Mac should stay available")
	}
}

func TestIPv6Peer(t *testing.T) {
	addr := netip.MustParseAddr("fd7a:115c:a1e0::babe")
	who := &apitype.WhoIsResponse{
		UserProfile: &tailcfg.UserProfile{ID: 4},
		Node:        &tailcfg.Node{User: 4, Addresses: []netip.Prefix{netip.PrefixFrom(addr, 128)}},
	}
	if !owns(who, 4, addr) || owns(who, 5, addr) || owns(who, 4, addr.Next()) {
		t.Fatal("peer ownership must match the exact node address on IPv6 too")
	}
}
