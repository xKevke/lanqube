package main

import (
	"fmt"
	"math/bits"
	"net"
	"sort"
)

type LocalInterface struct {
	Name    string
	Index   int
	Address uint32
	Netmask uint32
	MAC     string
}

func (i LocalInterface) Prefix() int       { return bits.OnesCount32(i.Netmask) }
func (i LocalInterface) Network() uint32   { return i.Address & i.Netmask }
func (i LocalInterface) Broadcast() uint32 { return i.Network() | ^i.Netmask }
func (i LocalInterface) CIDR() string      { return fmt.Sprintf("%s/%d", ipString(i.Network()), i.Prefix()) }
func (i LocalInterface) contains(ip uint32) bool {
	return ip&i.Netmask == i.Network()
}

// SuggestedRange is the host range of the network, capped to the /24 around the own
// address for very large networks.
func (i LocalInterface) SuggestedRange() string {
	if i.Prefix() >= 31 {
		return ipString(i.Address)
	}
	lo, hi := i.Network()+1, i.Broadcast()-1
	if hi-lo > 1022 {
		lo = i.Address&0xFFFFFF00 + 1
		hi = i.Address&0xFFFFFF00 + 254
	}
	return ipString(lo) + " - " + ipString(hi)
}

func ip4ToU32(ip net.IP) (uint32, bool) {
	v4 := ip.To4()
	if v4 == nil {
		return 0, false
	}
	return uint32(v4[0])<<24 | uint32(v4[1])<<16 | uint32(v4[2])<<8 | uint32(v4[3]), true
}

func u32ToIP(v uint32) net.IP { return net.IPv4(byte(v>>24), byte(v>>16), byte(v>>8), byte(v)) }

// localInterfaces lists all active IPv4 interfaces except loopback.
func localInterfaces() []LocalInterface {
	ifs, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var list []LocalInterface
	for _, ifi := range ifs {
		if ifi.Flags&net.FlagUp == 0 || ifi.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := ifi.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			ipn, ok := a.(*net.IPNet)
			if !ok {
				continue
			}
			addr, ok := ip4ToU32(ipn.IP)
			if !ok || len(ipn.Mask) < 4 {
				continue
			}
			m := ipn.Mask[len(ipn.Mask)-4:]
			li := LocalInterface{Name: cleanString(ifi.Name, 60), Index: ifi.Index, Address: addr,
				Netmask: uint32(m[0])<<24 | uint32(m[1])<<16 | uint32(m[2])<<8 | uint32(m[3])}
			if len(ifi.HardwareAddr) == 6 {
				li.MAC = formatMAC(ifi.HardwareAddr)
			}
			list = append(list, li)
		}
	}
	sort.SliceStable(list, func(a, b int) bool { return list[a].Name < list[b].Name })
	return list
}

// outboundAddress is the local address the system would use to reach the internet.
// A UDP "connect" only selects a route – no packet is sent.
func outboundAddress() (uint32, bool) {
	c, err := net.Dial("udp4", "192.0.2.1:9")
	if err != nil {
		return 0, false
	}
	defer c.Close()
	if ua, ok := c.LocalAddr().(*net.UDPAddr); ok {
		return ip4ToU32(ua.IP)
	}
	return 0, false
}

// currentNetwork picks the network this computer is in right now, together with its router.
// Preference: the default-route interface if it is a real LAN (not a point-to-point VPN),
// then any interface with a gateway, then any private network.
func currentNetwork(list []LocalInterface) (*LocalInterface, uint32) {
	gws := sysGateways()
	usable := func(i LocalInterface) bool { return i.Prefix() <= 30 && i.Prefix() >= 8 }
	pick := func(i LocalInterface) (*LocalInterface, uint32) {
		gw := gws[i.Index]
		if gw != 0 && !i.contains(gw) {
			gw = 0
		}
		return &i, gw
	}
	if out, ok := outboundAddress(); ok {
		for _, i := range list {
			if i.Address == out && usable(i) {
				return pick(i)
			}
		}
	}
	for _, i := range list {
		if gw := gws[i.Index]; gw != 0 && usable(i) && i.contains(gw) {
			return pick(i)
		}
	}
	for _, i := range list {
		if usable(i) && isPrivateIP(i.Address) && i.Address>>16 != 0xA9FE {
			return pick(i)
		}
	}
	return nil, 0
}
