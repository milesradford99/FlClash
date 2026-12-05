//go:build (ios || isp_packetflow) && with_gvisor

package iosbridge

import "core"

type Tunnel struct {
	coreTunnel *core.FixedISPPacketTunnel
}

func StartTunnel(home string, profile []byte) (*Tunnel, error) {
	tunnel, err := core.StartFixedISPPacketTunnel(home, profile)
	if err != nil {
		return nil, err
	}
	return &Tunnel{coreTunnel: tunnel}, nil
}

func (t *Tunnel) Input(packet []byte) { t.coreTunnel.Input(packet) }
func (t *Tunnel) ReadPacket() []byte  { return t.coreTunnel.ReadPacket() }
func (t *Tunnel) Status() []byte      { return t.coreTunnel.Status() }
func (t *Tunnel) NetworkChanged()     { t.coreTunnel.NetworkChanged() }
func (t *Tunnel) Stop()               { _ = t.coreTunnel.Close() }
