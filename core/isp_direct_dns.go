package core

import (
	"net/netip"
	"os"
	"slices"
	"strings"
	"sync"

	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/dns"
	"github.com/metacubex/mihomo/listener"
)

// While the TUN is up, the systemd-resolved stub in /etc/resolv.conf forwards to it, so a direct
// exit would get fake-ip answers. This file lists the servers of every link instead.
var resolvedUplinks = "/run/systemd/resolve/resolv.conf"

var uplinkDNS struct {
	sync.Mutex
	servers  []string
	resolver resolver.Resolver
}

func localDirectResolver() resolver.Resolver {
	servers := uplinkServers(resolvedUplinks, listener.GetTunConf().Inet4Address)
	uplinkDNS.Lock()
	defer uplinkDNS.Unlock()
	if len(servers) == 0 {
		uplinkDNS.servers, uplinkDNS.resolver = nil, nil
		return resolver.SystemResolver
	}
	if uplinkDNS.resolver == nil || !slices.Equal(uplinkDNS.servers, servers) {
		nameServers := make([]dns.NameServer, 0, len(servers))
		for _, server := range servers {
			nameServers = append(nameServers, dns.NameServer{Addr: server})
		}
		uplinkDNS.servers = servers
		uplinkDNS.resolver = dns.NewResolver(dns.Config{Main: nameServers, IPv6: true}).Resolver
	}
	return uplinkDNS.resolver
}

func uplinkServers(path string, tun []netip.Prefix) []string {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var servers []string
	for line := range strings.Lines(string(data)) {
		fields := strings.Fields(line)
		if len(fields) < 2 || fields[0] != "nameserver" {
			continue
		}
		address, err := netip.ParseAddr(fields[1])
		if err != nil || address.IsLoopback() || slices.ContainsFunc(tun, func(prefix netip.Prefix) bool {
			return prefix.Masked().Contains(address)
		}) {
			continue
		}
		server := netip.AddrPortFrom(address, 53).String()
		if !slices.Contains(servers, server) {
			servers = append(servers, server)
		}
	}
	return servers
}
