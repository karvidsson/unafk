package tsbridge

import (
	"context"
	"errors"
	"io"
	"log"
	"net"
	"net/netip"
	"strconv"
	"sync"
	"time"

	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

// A tunnel is a loopback TCP port whose connections are carried to one port
// on a tailnet machine through the embedded node. The Kotlin side then uses
// ordinary sockets and never touches Tailscale directly.

var (
	tunMu   sync.Mutex
	tunnels = map[int]net.Listener{}
)

// OpenTunnel returns a loopback port that forwards to targetIP:port.
func OpenTunnel(targetIP string, port int) (int, error) {
	mu.Lock()
	s := srv
	mu.Unlock()
	if s == nil {
		return 0, errors.New("not started")
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	local := ln.Addr().(*net.TCPAddr).Port
	tunMu.Lock()
	tunnels[local] = ln
	tunMu.Unlock()
	go serveTunnel(s, ln, net.JoinHostPort(targetIP, strconv.Itoa(port)))
	return local, nil
}

// CloseTunnel stops accepting on a port returned by OpenTunnel. Connections
// already open end when either side closes them.
func CloseTunnel(localPort int) {
	tunMu.Lock()
	ln := tunnels[localPort]
	delete(tunnels, localPort)
	tunMu.Unlock()
	if ln != nil {
		ln.Close()
	}
}

func closeAllTunnels() {
	tunMu.Lock()
	defer tunMu.Unlock()
	for p, ln := range tunnels {
		ln.Close()
		delete(tunnels, p)
	}
}

func serveTunnel(s *tsnet.Server, ln net.Listener, remote string) {
	for {
		local, err := ln.Accept()
		if err != nil {
			return // listener closed
		}
		go func() {
			defer local.Close()
			ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
			up, err := s.Dial(ctx, "tcp", remote)
			cancel()
			if err != nil {
				log.Printf("tunnel: dial %s: %v", remote, err)
				return
			}
			defer up.Close()
			go func() {
				io.Copy(up, local)
				up.Close()
			}()
			io.Copy(local, up)
		}()
	}
}

// PathTo wakes the connection to a tailnet address and reports how traffic
// will travel: "direct <ms>", "relay <ms>", or "" if the machine did not
// answer. A direct path can take a second or two to form, so it retries
// briefly before settling for the relay.
func PathTo(ip string) string {
	mu.Lock()
	s := srv
	mu.Unlock()
	if s == nil {
		return ""
	}
	addr, err := netip.ParseAddr(ip)
	if err != nil {
		return ""
	}
	lc, err := s.LocalClient()
	if err != nil {
		return ""
	}
	best := ""
	for i := 0; i < 5; i++ {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		res, err := lc.Ping(ctx, addr, tailcfg.PingDisco)
		cancel()
		if err != nil || res.Err != "" {
			time.Sleep(300 * time.Millisecond)
			continue
		}
		ms := strconv.Itoa(int(res.LatencySeconds * 1000))
		if res.Endpoint != "" {
			return "direct " + ms
		}
		best = "relay " + ms
		time.Sleep(400 * time.Millisecond)
	}
	return best
}
