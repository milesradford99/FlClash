package core

import (
	"bytes"
	"context"
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/sing/common/buf"
	"github.com/metacubex/sing/common/bufio"
)

type headerWritingConn struct {
	C.Conn
	written bytes.Buffer
}

func (c *headerWritingConn) FrontHeadroom() int { return 2 }

func (c *headerWritingConn) Write(p []byte) (int, error) { return c.written.Write(p) }

func (c *headerWritingConn) WriteBuffer(buffer *buf.Buffer) error {
	defer buffer.Release()
	buffer.ExtendHeader(2)
	_, err := c.written.Write(buffer.Bytes())
	return err
}

func TestObservedISPConnKeepsUpstreamFrontHeadroom(t *testing.T) {
	inner := &headerWritingConn{}
	conn := &observedISPConn{Conn: inner, monitor: &ispMonitor{}}
	if _, err := bufio.Copy(conn, bytes.NewReader([]byte("payload"))); err != nil {
		t.Fatal(err)
	}
	if got := inner.written.Len(); got != len("payload")+2 {
		t.Fatalf("written = %d bytes", got)
	}
}

func TestGlobalISPConfigUsesMonitorWithoutChromeListener(t *testing.T) {
	home := t.TempDir()
	previousHome := C.Path.HomeDir()
	defer C.SetHomeDir(previousHome)
	C.SetHomeDir(home)
	previousMonitor := activeISPMonitor.Swap(nil)
	defer activeISPMonitor.Store(previousMonitor)
	path := filepath.Join(home, "config.yaml")
	if err := os.WriteFile(path, []byte(`
mode: rule
proxies:
  - {name: vpn, type: socks5, server: 192.0.2.1, port: 1080}
  - {name: __flclash_isp_exit__, type: socks5, server: 192.0.2.2, port: 1080, udp: false, dialer-proxy: FlClash Shared VPN, x-flclash-expected-ip: 203.0.113.20}
proxy-groups:
  - {name: FlClash Shared VPN, type: select, proxies: [vpn], empty-fallback: REJECT}
rules:
  - MATCH,__flclash_isp_exit__
`), 0600); err != nil {
		t.Fatal(err)
	}
	cfg, source, err := loadSetupConfig(&SetupParams{})
	if err != nil {
		t.Fatal(err)
	}
	if !isGlobalISPConfig(cfg) {
		t.Fatal("the catch-all fixed exit was not recognized")
	}
	installISPMonitor(cfg, source)
	m := activeISPMonitor.Load()
	if m == nil || !m.global || m.expected.String() != "203.0.113.20" {
		t.Fatal("monitor did not start with the expected exit from the profile")
	}
	m.pause()
}

func testISPMonitor(t *testing.T, nodes ...string) *ispMonitor {
	t.Helper()
	selector := selectorGroup(t, ispSharedGroup, nodes...).Adapter().(*outboundgroup.Selector)
	m := &ispMonitor{selector: selector, members: selector.GetProxies(false), healthy: map[string]time.Time{}, state: "idle"}
	previous := activeISPMonitor.Swap(m)
	running := isRunning.Swap(true)
	m.configure(0, true, netip.MustParseAddr("203.0.113.20"))
	t.Cleanup(func() {
		m.pause()
		activeISPMonitor.Store(previous)
		isRunning.Store(running)
	})
	return m
}

func TestISPMonitorChoosesFirstHealthyBatchWithExpectedExit(t *testing.T) {
	m := testISPMonitor(t, "a", "b", "c", "d", "e")
	var mu sync.Mutex
	var calls []string
	m.probe = func(_ context.Context, node C.Proxy, readIP bool) (ispProbeResult, error) {
		mu.Lock()
		calls = append(calls, node.Name())
		mu.Unlock()
		if node.Name() == "a" {
			return ispProbeResult{}, errors.New("link failed")
		}
		latency := map[string]time.Duration{"b": 20, "c": 50, "d": 30}[node.Name()] * time.Millisecond
		result := ispProbeResult{latency: latency}
		if readIP {
			result.ip = "203.0.113.20"
			if node.Name() == "b" {
				result.ip = "203.0.113.21"
			}
		}
		return result, nil
	}
	m.request(m.activity(), false)
	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		state := m.status()
		if result, _ := state["switch"].(*ispSwitch); result != nil {
			if result.From != "a" || result.To != "d" || state["ip"] != "203.0.113.20" {
				t.Fatalf("unexpected switch: %+v (%v)", result, state)
			}
			mu.Lock()
			defer mu.Unlock()
			if len(calls) != 6 || slices.Contains(calls, "e") {
				t.Fatalf("unexpected probes: %v", calls)
			}
			return
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatalf("no recovery recorded: %v", m.status())
}

func TestGlobalISPMonitorBlocksUntilExpectedExitAndOnTotalFailure(t *testing.T) {
	m := testISPMonitor(t, "a", "b")
	m.global = true
	m.resetChoice()
	m.probe = func(_ context.Context, _ C.Proxy, readIP bool) (ispProbeResult, error) {
		if !readIP {
			t.Error("global probe did not check the observed exit")
		}
		return ispProbeResult{ip: "203.0.113.21"}, nil
	}
	exit := observedISP{monitor: m}
	if _, err := exit.DialContext(context.Background(), nil); err == nil {
		t.Fatal("unverified exit accepted a connection")
	}
	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		if m.status()["state"] == "down" {
			if !m.activity().blocked {
				t.Fatal("all candidates failed, but the exit is still open")
			}
			return
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatalf("no failure recorded: %v", m.status())
}

func TestISPMonitorDoesNotOverwriteManualSelectionDuringProbe(t *testing.T) {
	m := testISPMonitor(t, "a", "b", "c")
	started := make(chan struct{})
	released := make(chan struct{})
	m.probe = func(ctx context.Context, node C.Proxy, _ bool) (ispProbeResult, error) {
		if node.Name() == "a" {
			close(started)
			<-ctx.Done()
			close(released)
			return ispProbeResult{}, ctx.Err()
		}
		return ispProbeResult{ip: "203.0.113.20"}, nil
	}
	m.request(m.activity(), false)
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("probe did not start")
	}
	selectMu.Lock()
	err := m.selector.Set("c")
	m.resetChoice()
	selectMu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	select {
	case <-released:
	case <-time.After(time.Second):
		t.Fatal("probe was not canceled")
	}
	if state := m.status(); state["state"] != "idle" || state["switch"].(*ispSwitch) != nil {
		t.Fatalf("stale state after a manual pick: %v", state)
	}
}
