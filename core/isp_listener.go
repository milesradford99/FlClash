package core

import (
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	inbound "github.com/metacubex/mihomo/listener/inbound"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
)

const (
	ispInboundName  = "__flclash_chrome_isp__"
	ispOutboundName = "__flclash_isp_exit__"
	ispSharedGroup  = "FlClash Shared VPN"
	ispLocalPort    = "17890"
)

var ispListener C.InboundListener
var chromeDirectListener C.InboundListener

func updateISPListener(cfg *config.Config) {
	options, _ := ispListenerOption(cfg)
	updateDedicatedListener(&ispListener, options)
	updateDedicatedListener(&chromeDirectListener, chromeDirectOption(cfg))
}

func updateDedicatedListener(current *C.InboundListener, options *inbound.MixedOption) {
	if *current != nil {
		if options != nil && options.Equal((*current).Config()) {
			return
		}
		_ = (*current).Close()
		*current = nil
	}
	if options == nil {
		return
	}

	listener, err := inbound.NewMixed(options)
	if err == nil {
		err = listener.Listen(tunnel.Tunnel)
	}
	if err != nil {
		if listener != nil {
			_ = listener.Close()
		}
		log.Warnln("Dedicated listener %s could not start: %v", options.Name(), err)
		return
	}
	*current = listener
}

func ispListenerOption(cfg *config.Config) (*inbound.MixedOption, bool) {
	listener := cfg.Listeners[ispInboundName]
	if listener == nil || cfg.Proxies[ispOutboundName] == nil || cfg.Proxies[ispSharedGroup] == nil {
		return nil, false
	}
	options, ok := listener.Config().(*inbound.MixedOption)
	if !ok || options.Listen != "127.0.0.1" || options.Port != ispLocalPort ||
		options.SpecialRules != "" || options.SpecialProxy != ispOutboundName || options.UDP ||
		ispSelector(cfg) == nil {
		return nil, false
	}
	return options, true
}

func ispSelector(cfg *config.Config) *outboundgroup.Selector {
	exit, upstream := cfg.Proxies[ispOutboundName], cfg.Proxies[ispSharedGroup]
	if exit == nil || upstream == nil || exit.Type() != C.Socks5 ||
		exit.SupportUDP() || exit.ProxyInfo().DialerProxy != ispSharedGroup {
		return nil
	}
	group, ok := upstream.Adapter().(*outboundgroup.Selector)
	if !ok || group.EmptyFallback().Name() != "REJECT" {
		return nil
	}
	members := group.GetProxies(false)
	if len(members) == 0 {
		return nil
	}
	for _, proxy := range members {
		if proxy.Addr() == "" || proxy.ProxyInfo().DialerProxy != "" {
			return nil
		}
	}
	return group
}

func isGlobalISPConfig(cfg *config.Config) bool {
	if cfg == nil || cfg.General == nil || cfg.General.Mode != tunnel.Rule || len(cfg.Rules) != 1 {
		return false
	}
	rule := cfg.Rules[0]
	if wrapped, ok := rule.(C.RuleWrapper); ok && wrapped.IsDisabled() {
		return false
	}
	return rule.RuleType() == C.MATCH && rule.Adapter() == ispOutboundName && ispSelector(cfg) != nil
}

func stopISPListener() {
	updateDedicatedListener(&ispListener, nil)
	updateDedicatedListener(&chromeDirectListener, nil)
}
