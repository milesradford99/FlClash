//go:build (ios || isp_packetflow) && with_gvisor

package core

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/netip"
	"runtime/debug"
	"sync"
	"time"

	"github.com/metacubex/gvisor/pkg/buffer"
	"github.com/metacubex/gvisor/pkg/tcpip"
	"github.com/metacubex/gvisor/pkg/tcpip/header"
	"github.com/metacubex/gvisor/pkg/tcpip/link/channel"
	"github.com/metacubex/gvisor/pkg/tcpip/stack"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/listener/sing"
	"github.com/metacubex/mihomo/listener/sing_tun"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
	singtun "github.com/metacubex/sing-tun"
)

const packetMTU = 1500

var packetRunMu sync.Mutex
var packetRun *FixedISPPacketTunnel

type FixedISPPacketTunnel struct {
	mu          sync.RWMutex
	ctx         context.Context
	cancel      context.CancelFunc
	endpoint    *channel.Endpoint
	deviceStack singtun.Stack
}

func StartFixedISPPacketTunnel(home string, profile []byte) (*FixedISPPacketTunnel, error) {
	packetRunMu.Lock()
	defer packetRunMu.Unlock()
	if packetRun != nil {
		return nil, errors.New("fixed ISP tunnel is already active")
	}
	debug.SetMemoryLimit(40 << 20)
	if err := handleInit(&InitParams{HomeDir: home}); err != nil {
		return nil, err
	}
	cfg, err := executor.ParseWithBytes(profile)
	if err != nil || !isGlobalISPConfig(cfg) {
		handleShutdown()
		return nil, errors.New("the fixed ISP profile is invalid")
	}

	ipv4 := []netip.Prefix{netip.MustParsePrefix("198.18.0.1/30")}
	ipv6 := []netip.Prefix{netip.MustParsePrefix("fd18:18::1/64")}
	handler, err := sing.NewListenerHandler(sing.ListenerConfig{Tunnel: tunnel.Tunnel, Type: constant.TUN})
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithCancel(context.Background())
	t := &FixedISPPacketTunnel{ctx: ctx, cancel: cancel, endpoint: channel.New(256, packetMTU, "")}
	t.deviceStack, err = singtun.NewGVisor(singtun.StackOptions{
		Context:     ctx,
		Tun:         t,
		TunOptions:  singtun.Options{MTU: packetMTU, Inet4Address: ipv4, Inet6Address: ipv6},
		UDPTimeout:  60 * time.Second,
		ICMPTimeout: 15 * time.Second,
		Handler: &sing_tun.ListenerHandler{
			ListenerHandler: handler,
			DnsAddrPorts: []netip.AddrPort{
				netip.MustParseAddrPort("198.18.0.2:53"),
				netip.MustParseAddrPort("[fd18:18::2]:53"),
			},
			Inet4Address: ipv4, Inet6Address: ipv6, DisableICMPForwarding: true,
		},
		Logger: log.SingLogger,
	})
	if err == nil {
		err = t.deviceStack.Start()
	}
	if err != nil {
		cancel()
		t.endpoint.Close()
		handleShutdown()
		return nil, err
	}
	configMu.Lock()
	setRunning(true)
	applyParsedConfig(cfg, profile, nil)
	configMu.Unlock()
	packetRun = t
	if monitor := activeISPMonitor.Load(); monitor != nil {
		monitor.request(monitor.activity(), false)
	}
	return t, nil
}

func (t *FixedISPPacketTunnel) Input(packet []byte) {
	if len(packet) == 0 || len(packet) > packetMTU {
		return
	}
	var protocol tcpip.NetworkProtocolNumber
	switch packet[0] >> 4 {
	case 4:
		protocol = header.IPv4ProtocolNumber
	case 6:
		protocol = header.IPv6ProtocolNumber
	default:
		return
	}
	t.mu.RLock()
	defer t.mu.RUnlock()
	if t.ctx.Err() != nil {
		return
	}
	pkt := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(packet)})
	defer pkt.DecRef()
	t.endpoint.InjectInbound(protocol, pkt)
}

func (t *FixedISPPacketTunnel) ReadPacket() []byte {
	packet := t.endpoint.ReadContext(t.ctx)
	if packet == nil {
		return nil
	}
	defer packet.DecRef()
	view := packet.ToView()
	defer view.Release()
	return append([]byte(nil), view.AsSlice()...)
}

func (t *FixedISPPacketTunnel) Status() []byte {
	data, _ := json.Marshal(handleISPStatus()["isp_health"])
	return data
}

func (t *FixedISPPacketTunnel) NetworkChanged() {
	packetRunMu.Lock()
	defer packetRunMu.Unlock()
	if packetRun == t {
		handleResetNetwork()
	}
}

func (t *FixedISPPacketTunnel) Close() error {
	packetRunMu.Lock()
	defer packetRunMu.Unlock()
	if packetRun != t {
		return nil
	}
	t.mu.Lock()
	t.cancel()
	err := t.deviceStack.Close()
	t.endpoint.Close()
	t.mu.Unlock()
	handleCloseConnections()
	handleShutdown()
	packetRun = nil
	return err
}

func (t *FixedISPPacketTunnel) NewEndpoint() (stack.LinkEndpoint, stack.NICOptions, error) {
	return t.endpoint, stack.NICOptions{}, nil
}

func (t *FixedISPPacketTunnel) WritePacket(pkt *stack.PacketBuffer) (int, error) {
	var packets stack.PacketBufferList
	packets.PushBack(pkt)
	if n, err := t.endpoint.WritePackets(packets); err != nil || n == 0 {
		return 0, io.ErrShortWrite
	}
	return pkt.Size(), nil
}

func (t *FixedISPPacketTunnel) Read([]byte) (int, error)  { return 0, errors.ErrUnsupported }
func (t *FixedISPPacketTunnel) Write([]byte) (int, error) { return 0, errors.ErrUnsupported }
