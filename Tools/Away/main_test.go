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
