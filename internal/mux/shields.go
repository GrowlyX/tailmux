package mux

import (
	"encoding/binary"
	"errors"

	"tailscale.com/net/packet"
	"tailscale.com/net/tstun"
	"tailscale.com/tsnet"
	"tailscale.com/types/ipproto"
	"tailscale.com/wgengine/filter"
)

// blockPeerAPI refuses inbound TCP to the node's PeerAPI. The packet filter
// lets PeerAPI through whatever shields-up says (its checks happen in each
// handler), and Taildrop's own checks ignore shields-up, so without this a
// shields-up tailnet could still send files here.
func blockPeerAPI(srv *tsnet.Server) error {
	tun, ok := srv.Sys().Tun.GetOK()
	if !ok {
		return errors.New("no tun device to guard PeerAPI on")
	}
	tun.PostFilterPacketInboundFromWireGuardAppConnector.Store(func(p *packet.Parsed, w *tstun.Wrapper) filter.Response {
		if p.IPProto != ipproto.TCP || w.PeerAPIPort == nil {
			return filter.Accept
		}
		if port, ok := w.PeerAPIPort(p.Dst.Addr()); !ok || port != p.Dst.Port() {
			return filter.Accept
		}
		// Answer a SYN with a reset: after a silent drop the sender keeps
		// retrying for about two minutes before it gives up.
		if p.TCPFlags&(packet.TCPSyn|packet.TCPAck) == packet.TCPSyn {
			if rst := tcpReset(p); rst != nil {
				w.TryInjectOutbound(rst)
			}
		}
		return filter.Drop
	})
	return nil
}

// tcpReset builds the RST+ACK that refuses the TCP SYN p.
func tcpReset(p *packet.Parsed) []byte {
	const tcpLen = 20
	b := p.Buffer()
	var ip packet.Header
	off := 40 // IPv6 header; tailscale only lets fragments through as extensions
	switch p.IPVersion {
	case 4:
		off = int(b[0]&0x0f) * 4
		ip = packet.IP4Header{IPProto: ipproto.TCP, Src: p.Dst.Addr(), Dst: p.Src.Addr()}
	case 6:
		ip = packet.IP6Header{IPProto: ipproto.TCP, Src: p.Dst.Addr(), Dst: p.Src.Addr()}
	default:
		return nil
	}
	if len(b) < off+tcpLen {
		return nil
	}
	out := packet.Generate(ip, make([]byte, tcpLen))
	t := out[ip.Len():]
	binary.BigEndian.PutUint16(t[0:], p.Dst.Port())
	binary.BigEndian.PutUint16(t[2:], p.Src.Port())
	binary.BigEndian.PutUint32(t[8:], binary.BigEndian.Uint32(b[off+4:])+1) // ack the SYN
	t[12] = tcpLen / 4 << 4
	t[13] = byte(packet.TCPRst | packet.TCPAck)

	// Checksum over the pseudo-header and the TCP header.
	var sum uint32
	add := func(s []byte) {
		for i := 0; i+1 < len(s); i += 2 {
			sum += uint32(binary.BigEndian.Uint16(s[i:]))
		}
	}
	add(p.Dst.Addr().AsSlice())
	add(p.Src.Addr().AsSlice())
	sum += uint32(ipproto.TCP) + tcpLen
	add(t)
	for sum > 0xffff {
		sum = sum>>16 + sum&0xffff
	}
	binary.BigEndian.PutUint16(t[16:], ^uint16(sum))
	return out
}
