//go:build ios || isp_packetflow

package iosbridge

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/metacubex/mihomo/config"
	"go.yaml.in/yaml/v3"
)

const (
	ispExit  = "__flclash_isp_exit__"
	vpnGroup = "FlClash Shared VPN"
	ispDNS   = "https://1.1.1.1/dns-query#" + ispExit
)

var vpnTypes = map[string]bool{
	"anytls": true, "http": true, "hysteria": true, "hysteria2": true,
	"mieru": true, "shadowquic": true, "snell": true, "socks5": true,
	"ss": true, "ssr": true, "ssh": true, "sudoku": true, "trojan": true,
	"tuic": true, "vless": true, "vmess": true, "wireguard": true,
}

// BuildProfile compiles a subscription into a fixed-exit config. Only the
// supported inline VPN nodes and the supplied ISP exit can route traffic.
func BuildProfile(subscription []byte, socksURL, expectedIP string, previous []byte) ([]byte, error) {
	return buildProfile(subscription, socksURL, expectedIP, previous, net.DefaultResolver.LookupNetIP)
}

type lookupAddress func(context.Context, string, string) ([]netip.Addr, error)

func buildProfile(subscription []byte, socksURL, expectedIP string, previous []byte, lookup lookupAddress) ([]byte, error) {
	if len(subscription) == 0 || len(subscription) > 16<<20 {
		return nil, errors.New("invalid VPN subscription size")
	}
	isp, err := url.Parse(strings.TrimSpace(socksURL))
	if err != nil || isp.Scheme != "socks5" || isp.Hostname() == "" ||
		isp.RawQuery != "" || isp.ForceQuery || isp.Fragment != "" ||
		(isp.Path != "" && isp.Path != "/") {
		return nil, errors.New("enter a SOCKS5 connection URL")
	}
	port, err := strconv.Atoi(isp.Port())
	if err != nil || port < 1 || port > 65535 || isp.User == nil {
		return nil, errors.New("the ISP requires a port and credentials")
	}
	user, password := isp.User.Username(), ""
	password, _ = isp.User.Password()
	if len(user) == 0 || len(password) == 0 || len(user) > 255 || len(password) > 255 {
		return nil, errors.New("the ISP credentials are invalid")
	}
	expectedIP = strings.TrimSpace(expectedIP)
	if expectedIP != "" {
		addr, err := netip.ParseAddr(expectedIP)
		if err != nil || addr.Zone() != "" {
			return nil, errors.New("invalid expected exit IP")
		}
		expectedIP = addr.Unmap().String()
	}
	var source struct {
		Proxies []map[string]any `yaml:"proxies"`
	}
	if err := yaml.Unmarshal(subscription, &source); err != nil {
		return nil, errors.New("invalid VPN subscription")
	}
	var snapshot struct {
		Hosts map[string][]string `yaml:"hosts"`
	}
	_ = yaml.Unmarshal(previous, &snapshot)
	hosts := make(map[string][]string)
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	resolve := func(host string) []string {
		host = strings.ToLower(host)
		if result, ok := hosts[host]; ok {
			return result
		}
		var result []string
		if ip, err := netip.ParseAddr(host); err == nil {
			if usableEndpoint(ip) {
				result = append(result, ip.String())
			}
		} else if host != "" {
			query, done := context.WithTimeout(ctx, 2*time.Second)
			ips, _ := lookup(query, "ip4", host)
			done()
			for _, ip := range ips {
				if usableEndpoint(ip) {
					result = append(result, ip.String())
				}
			}
			if len(result) == 0 {
				for _, address := range snapshot.Hosts[host] {
					if ip, err := netip.ParseAddr(address); err == nil && usableEndpoint(ip) {
						result = append(result, ip.String())
					}
				}
			}
		}
		if len(result) != 0 {
			hosts[host] = result
		}
		return result
	}
	if len(resolve(isp.Hostname())) == 0 {
		return nil, errors.New("the ISP server needs a usable IPv4 address")
	}
	seen := make(map[string]bool)
	var proxies []map[string]any
	var names []string
	for _, node := range source.Proxies {
		typ, _ := node["type"].(string)
		name, _ := node["name"].(string)
		server, _ := node["server"].(string)
		port, _ := node["port"].(int)
		dialer, _ := node["dialer-proxy"].(string)
		if !vpnTypes[typ] || strings.TrimSpace(name) == "" || port < 1 || port > 65535 ||
			dialer != "" || node["ports"] != nil || node["port-hopping"] != nil ||
			len(resolve(server)) == 0 {
			continue
		}
		name = "VPN / " + name
		if seen[name] {
			return nil, errors.New("VPN nodes must have unique names")
		}
		seen[name] = true
		node["name"] = name
		proxies = append(proxies, node)
		names = append(names, name)
	}
	if len(names) == 0 {
		return nil, errors.New("the subscription needs supported inline VPN nodes")
	}
	proxies = append(proxies, map[string]any{
		"name": ispExit, "type": "socks5", "server": isp.Hostname(), "port": port,
		"username": user, "password": password, "udp": false, "dialer-proxy": vpnGroup,
		"x-flclash-expected-ip": expectedIP,
	})
	output, err := yaml.Marshal(map[string]any{
		"mode": "rule", "ipv6": true, "allow-lan": false,
		"hosts":   hosts,
		"profile": map[string]any{"store-selected": false},
		"proxies": proxies,
		"proxy-groups": []map[string]any{{
			"name": vpnGroup, "type": "select", "proxies": names, "empty-fallback": "REJECT",
		}},
		"rules": []string{"MATCH," + ispExit},
		"dns": map[string]any{
			"enable": true, "ipv6": false, "use-hosts": true, "use-system-hosts": false,
			"enhanced-mode": "fake-ip", "fake-ip-range": "198.18.128.1/17",
			"nameserver": []string{ispDNS}, "proxy-server-nameserver": []string{ispDNS},
		},
	})
	if err != nil {
		return nil, errors.New("could not create the fixed ISP profile")
	}
	if _, err := config.Parse(output); err != nil {
		return nil, errors.New("the subscription contains an invalid VPN node")
	}
	return output, nil
}

func usableEndpoint(ip netip.Addr) bool {
	return ip.Is4() && ip.IsGlobalUnicast() && !ip.IsPrivate() &&
		!netip.MustParsePrefix("198.18.0.0/15").Contains(ip)
}
