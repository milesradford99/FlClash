package core

import (
	"context"

	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/component/loopback"
	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	inbound "github.com/metacubex/mihomo/listener/inbound"
)

const (
	chromeDirectInbound = "__flclash_chrome_direct__"
	localDirectOutbound = "__flclash_local_direct__"
	chromeDirectPort    = "17891"
)

func chromeDirectOption(cfg *config.Config) *inbound.MixedOption {
	listener := cfg.Listeners[chromeDirectInbound]
	if listener == nil {
		return nil
	}
	options, ok := listener.Config().(*inbound.MixedOption)
	_, valid := cfg.Proxies[localDirectOutbound].(localDirect)
	if !ok || !valid || options.Listen != "127.0.0.1" || options.Port != chromeDirectPort ||
		options.SpecialRules != "" || options.SpecialProxy != localDirectOutbound || options.UDP {
		return nil
	}
	return options
}

func installChromeDirect(cfg *config.Config) {
	if _, ok := ispListenerOption(cfg); !ok {
		return
	}
	proxy := cfg.Proxies[localDirectOutbound]
	if proxy != nil && proxy.Type() == C.Direct && proxy.ProxyInfo().DialerProxy == "" {
		cfg.Proxies[localDirectOutbound] = localDirect{Proxy: proxy, loopback: loopback.NewDetector()}
	}
}

type localDirect struct {
	C.Proxy
	loopback *loopback.Detector
}

func (p localDirect) DialContext(ctx context.Context, metadata *C.Metadata) (C.Conn, error) {
	if err := p.loopback.CheckConn(metadata); err != nil {
		return nil, err
	}
	ctx = resolver.WithInitiator(ctx, resolver.InitiatorDirect)
	conn, err := dialer.DialContext(ctx, "tcp", metadata.RemoteAddress(), dialer.WithResolver(resolver.SystemResolver))
	if err != nil {
		return nil, err
	}
	return p.loopback.NewConn(outbound.NewConn(conn, p)), nil
}

func (p localDirect) ListenPacketContext(ctx context.Context, metadata *C.Metadata) (C.PacketConn, error) {
	if err := resolveLocalDirectUDP(ctx, metadata); err != nil {
		return nil, err
	}
	destination := metadata.Clone()
	destination.Host = ""
	conn, err := p.Proxy.ListenPacketContext(ctx, destination)
	if err != nil {
		return nil, err
	}
	return localDirectPacketConn{PacketConn: conn}, nil
}

type localDirectPacketConn struct {
	C.PacketConn
}

func (localDirectPacketConn) ResolveUDP(ctx context.Context, metadata *C.Metadata) error {
	return resolveLocalDirectUDP(ctx, metadata)
}

func resolveLocalDirectUDP(ctx context.Context, metadata *C.Metadata) error {
	if metadata.Host == "" {
		return nil
	}
	ctx = resolver.WithInitiator(ctx, resolver.InitiatorDirect)
	address, err := resolver.ResolveIPWithResolver(ctx, metadata.Host, resolver.SystemResolver)
	if err == nil {
		metadata.DstIP = address
	}
	return err
}
