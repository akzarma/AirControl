package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"io"
	"net"
	"net/http"
	"strconv"
	"time"

	"github.com/coder/websocket"
	wt "github.com/quic-go/webtransport-go"
)

// Each bidirectional stream starts with a type, never a client-provided
// URL or HTTP header. Types 0 and 1 carry a single request. The others
// carry length-prefixed messages to one existing WebSocket handler.
var paths = [...]string{"/hello", "/control", "/pointer", "/screen", "/voice", "/sharing"}

type bridge struct {
	address, host string
	headers       http.Header
	client        *http.Client
}

func newBridge(cfg config, origin, peer string) *bridge {
	h := http.Header{}
	h.Set("Origin", origin)
	h.Set("X-AirControl-Bridge", cfg.Secret)
	h.Set("X-AirControl-Peer", peer)
	return &bridge{
		address: net.JoinHostPort("127.0.0.1", strconv.Itoa(int(cfg.Port))),
		host:    cfg.Name + ":8431", headers: h,
		client: &http.Client{
			Transport:     &http.Transport{DisableCompression: true, DisableKeepAlives: true, ResponseHeaderTimeout: 6 * time.Second},
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
	}
}
func readFrame(r io.Reader, limit uint32) ([]byte, error) {
	var n uint32
	if err := binary.Read(r, binary.BigEndian, &n); err != nil {
		return nil, err
	}
	if n == 0 || n > limit {
		return nil, io.ErrUnexpectedEOF
	}
	b := make([]byte, n)
	_, err := io.ReadFull(r, b)
	return b, err
}
func (b *bridge) serve(ctx context.Context, s *wt.Stream) {
	defer s.CancelRead(1)
	defer s.Close()
	s.SetDeadline(time.Now().Add(6 * time.Second))
	var mode [1]byte
	if _, err := io.ReadFull(s, mode[:]); err != nil || int(mode[0]) >= len(paths) {
		return
	}
	path := paths[mode[0]]
	if mode[0] < 2 {
		method := http.MethodGet
		var body []byte
		if mode[0] == 1 {
			method = http.MethodPost
			var err error
			body, err = readFrame(s, 12288)
			if err != nil {
				return
			}
		}
		s.SetDeadline(time.Now().Add(15 * time.Second))
		req, err := http.NewRequestWithContext(ctx, method, "http://"+b.address+path, bytes.NewReader(body))
		if err != nil {
			return
		}
		req.Host = b.host
		req.Header = b.headers.Clone()
		req.Header.Set("Content-Type", "application/json")
		reply, err := b.client.Do(req)
		if err != nil {
			return
		}
		defer reply.Body.Close()
		if err = binary.Write(s, binary.BigEndian, uint16(reply.StatusCode)); err != nil {
			return
		}
		io.Copy(s, io.LimitReader(reply.Body, 4<<20))
		return
	}
	c, _, err := websocket.Dial(ctx, "ws://"+b.address+path, &websocket.DialOptions{
		Host: b.host, HTTPHeader: b.headers.Clone(), HTTPClient: b.client,
	})
	if err != nil {
		return
	}
	defer c.CloseNow()
	c.SetReadLimit(4 << 20)
	s.SetDeadline(time.Time{})
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	go func() {
		defer cancel()
		for {
			frame, err := readFrame(s, 65536)
			if err != nil || c.Write(ctx, websocket.MessageBinary, frame) != nil {
				return
			}
		}
	}()
	for {
		kind, frame, err := c.Read(ctx)
		if err != nil || kind != websocket.MessageBinary {
			return
		}
		s.SetWriteDeadline(time.Now().Add(6 * time.Second))
		if binary.Write(s, binary.BigEndian, uint32(len(frame))) != nil {
			return
		}
		if _, err = s.Write(frame); err != nil {
			return
		}
	}
}
