package core

import (
	"context"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/component/loopback"
	"github.com/metacubex/mihomo/component/resolver"
	C "github.com/metacubex/mihomo/constant"
)

type localDirectTestResolver struct {
	resolver.Resolver
	address netip.Addr
}

func (r localDirectTestResolver) Invalid() bool { return true }

func (r localDirectTestResolver) LookupIP(context.Context, string) ([]netip.Addr, error) {
	return []netip.Addr{r.address}, nil
}

func (r localDirectTestResolver) LookupIPv4(ctx context.Context, host string) ([]netip.Addr, error) {
	return r.LookupIP(ctx, host)
}

func (localDirectTestResolver) LookupIPv6(context.Context, string) ([]netip.Addr, error) {
	return nil, resolver.ErrIPNotFound
}

func TestLocalDirectUsesLocalDNSForTCPAndUDP(t *testing.T) {
	loopbackIP := netip.MustParseAddr("127.0.0.1")
	system, direct, defaultDNS := resolver.SystemResolver, resolver.DirectHostResolver, resolver.DefaultResolver
	t.Cleanup(func() {
		resolver.SystemResolver, resolver.DirectHostResolver, resolver.DefaultResolver = system, direct, defaultDNS
	})
	uplinks := resolvedUplinks
	t.Cleanup(func() { resolvedUplinks = uplinks })
	resolvedUplinks = filepath.Join(t.TempDir(), "absent")
	resolver.SystemResolver = localDirectTestResolver{address: loopbackIP}
	subscriptionDNS := localDirectTestResolver{address: netip.MustParseAddr("127.0.0.2")}
	resolver.DirectHostResolver, resolver.DefaultResolver = subscriptionDNS, subscriptionDNS

	proxy, err := adapter.ParseProxy(map[string]any{"name": localDirectOutbound, "type": "direct"})
	if err != nil {
		t.Fatal(err)
	}
	local := localDirect{Proxy: proxy, loopback: loopback.NewDetector()}
	server, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	host := "flclash-local-direct.test"
	meta := &C.Metadata{Host: host, DstPort: uint16(server.Addr().(*net.TCPAddr).Port)}
	conn, err := local.DialContext(ctx, meta)
	if err != nil {
		t.Fatal(err)
	}
	conn.Close()

	packet, err := local.ListenPacketContext(ctx, meta)
	if err != nil {
		t.Fatal(err)
	}
	defer packet.Close()
	if meta.DstIP != loopbackIP {
		t.Fatalf("UDP connection resolved to %v, want %v", meta.DstIP, loopbackIP)
	}
	next := &C.Metadata{Host: host}
	if err = packet.ResolveUDP(ctx, next); err != nil || next.DstIP != loopbackIP {
		t.Fatalf("later UDP lookup returned %v, %v", next.DstIP, err)
	}
}

func TestUplinkServersSkipTheStubAndTheTun(t *testing.T) {
	path := filepath.Join(t.TempDir(), "resolv.conf")
	config := "# resolved\nnameserver 127.0.0.53\nnameserver 198.18.0.2\nnameserver 192.168.1.1\n" +
		"nameserver 192.168.1.1\nnameserver fe80::1%eth0\nsearch lan\n"
	if err := os.WriteFile(path, []byte(config), 0o600); err != nil {
		t.Fatal(err)
	}
	got := uplinkServers(path, []netip.Prefix{netip.MustParsePrefix("198.18.0.1/30")})
	if want := []string{"192.168.1.1:53", "[fe80::1%eth0]:53"}; !slices.Equal(got, want) {
		t.Fatalf("uplinkServers = %v, want %v", got, want)
	}
	if got = uplinkServers(path+".missing", nil); got != nil {
		t.Fatalf("a missing file returned %v", got)
	}
}
