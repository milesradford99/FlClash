//go:build ios || isp_packetflow

package iosbridge

import (
	"context"
	"errors"
	"net/netip"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/config"
)

const testSubscription = `
proxies:
  - {name: first, type: socks5, server: upstream.example.test, port: 1080}
  - {name: direct, type: direct}
rules:
  - MATCH,DIRECT
mixed-port: 12345
allow-lan: true
`

func TestBuildProfileUsesFixedExit(t *testing.T) {
	lookup := func(_ context.Context, _, host string) ([]netip.Addr, error) {
		if host != "upstream.example.test" {
			return nil, errors.New("unexpected lookup")
		}
		return []netip.Addr{netip.MustParseAddr("192.0.2.10")}, nil
	}
	result, err := buildProfile([]byte(testSubscription), "socks5://user:p%40ss@192.0.2.20:1081", "203.0.113.1", nil, lookup)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := config.UnmarshalRawConfig(result)
	if err != nil {
		t.Fatal(err)
	}
	if len(raw.Rule) != 1 || raw.Rule[0] != "MATCH,"+ispExit || raw.MixedPort != 0 || raw.AllowLan {
		t.Fatal("subscription routing or listeners escaped the fixed profile")
	}
	if len(raw.Proxy) != 2 || raw.Proxy[1]["dialer-proxy"] != vpnGroup ||
		raw.Proxy[1]["udp"] != false || raw.Proxy[1]["password"] != "p@ss" ||
		raw.Proxy[1]["x-flclash-expected-ip"] != "203.0.113.1" {
		t.Fatal("unexpected fixed exit config")
	}
	if len(raw.DNS.NameServer) != 1 || raw.DNS.NameServer[0] != ispDNS {
		t.Fatal("DNS is not routed through the fixed exit")
	}
	if _, err := buildProfile([]byte(testSubscription), "socks5://user:pass@192.0.2.20:1081", "", result,
		func(context.Context, string, string) ([]netip.Addr, error) { return nil, errors.New("DNS unavailable") }); err != nil {
		t.Fatalf("refresh dropped the last usable DNS pin: %v", err)
	}
}

func TestBuildProfileRejectsMissingOrChainedNodes(t *testing.T) {
	subscription := strings.Replace(testSubscription, "port: 1080", "port: 1080, dialer-proxy: wrapper", 1)
	_, err := buildProfile([]byte(subscription), "socks5://user:pass@192.0.2.20:1081", "", nil,
		func(context.Context, string, string) ([]netip.Addr, error) { return nil, errors.New("DNS unavailable") })
	if err == nil {
		t.Fatal("the subscription had no usable first-hop VPN nodes")
	}
}
