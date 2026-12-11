package main

import (
	"context"
	"crypto/rand"
	"fmt"
	"os"
	"sort"
	"sync"
	"time"
)

func newUUID() string {
	var b [16]byte
	rand.Read(b[:])
	b[6] = b[6]&0x0F | 0x40
	b[8] = b[8]&0x3F | 0x80
	return fmt.Sprintf("%08X-%04X-%04X-%04X-%012X", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

// Engine scans a list of addresses. It is independent of the user interface;
// callbacks arrive on background goroutines.
type Engine struct {
	rangeText  string
	addrs      []uint32
	opt        ScanOptions
	onDevice   func(Device)
	onProgress func(done, total int)

	ctx    context.Context
	cancel context.CancelFunc

	mu      sync.Mutex
	devices map[uint32]Device
	done    int

	pauseMu sync.Mutex
	pauseC  *sync.Cond
	paused  bool

	ifaces  []LocalInterface
	gateway uint32
}

func newEngine(rangeText string, addrs []uint32, opt ScanOptions) *Engine {
	e := &Engine{rangeText: rangeText, addrs: addrs, opt: opt, devices: map[uint32]Device{}}
	e.ctx, e.cancel = context.WithCancel(context.Background())
	e.pauseC = sync.NewCond(&e.pauseMu)
	e.onDevice = func(Device) {}
	e.onProgress = func(int, int) {}
	if e.opt.Concurrency < 1 {
		e.opt.Concurrency = 1
	}
	return e
}

func (e *Engine) Cancel() {
	e.cancel()
	e.SetPaused(false)
}

func (e *Engine) SetPaused(p bool) {
	e.pauseMu.Lock()
	e.paused = p
	e.pauseC.Broadcast()
	e.pauseMu.Unlock()
}

func (e *Engine) waitIfPaused() {
	e.pauseMu.Lock()
	for e.paused {
		e.pauseC.Wait()
	}
	e.pauseMu.Unlock()
}

func (e *Engine) cancelled() bool { return e.ctx.Err() != nil }

func (e *Engine) ifaceFor(ip uint32) *LocalInterface {
	for i := range e.ifaces {
		if e.ifaces[i].Prefix() >= 8 && e.ifaces[i].contains(ip) {
			return &e.ifaces[i]
		}
	}
	return nil
}

func (e *Engine) report(d Device) {
	d.normalize()
	e.mu.Lock()
	e.devices[d.IPValue] = d
	e.mu.Unlock()
	e.onDevice(d)
}

// Run blocks until the scan is finished or cancelled and returns the record.
func (e *Engine) Run() ScanRecord {
	started := time.Now()
	e.ifaces = localInterfaces()
	if cur, gw := currentNetwork(e.ifaces); cur != nil {
		e.gateway = gw
	}

	slots := make(chan struct{}, e.opt.Concurrency)
	var wg sync.WaitGroup
	for _, ip := range e.addrs {
		if e.cancelled() {
			break
		}
		slots <- struct{}{}
		wg.Add(1)
		go func(ip uint32) {
			defer func() {
				<-slots
				e.mu.Lock()
				e.done++
				done := e.done
				e.mu.Unlock()
				e.onProgress(done, len(e.addrs))
				wg.Done()
			}()
			e.probe(ip)
		}(ip)
	}
	wg.Wait()
	if !e.cancelled() {
		e.lateNamePass()
	}

	e.mu.Lock()
	list := make([]Device, 0, len(e.devices))
	open := 0
	for _, d := range e.devices {
		list = append(list, d)
		open += len(d.Ports)
	}
	scanned := e.done
	e.mu.Unlock()
	sort.Slice(list, func(i, j int) bool { return list[i].IPValue < list[j].IPValue })

	host, _ := os.Hostname()
	return ScanRecord{
		ID: newUUID(), App: appName, FormatVersion: 1, Range: e.rangeText,
		StartedAt: JTime{started}, FinishedAt: now(), Host: cleanString(host, 120),
		Stats:   ScanStats{Scanned: scanned, Alive: len(list), Dead: scanned - len(list), OpenPorts: open},
		Devices: list,
	}
}

func (e *Engine) enrichVendor(d *Device) {
	if d.MAC == "" {
		return
	}
	d.RandomizedMAC = isRandomizedMAC(d.MAC)
	if d.Vendor == "" {
		d.Vendor = vendorFor(d.MAC)
		if d.Vendor == "" && d.RandomizedMAC {
			d.Vendor = "Private (zufällige) Adresse"
		}
	}
}

func (e *Engine) probe(ip uint32) {
	e.waitIfPaused()
	if e.cancelled() {
		return
	}
	d := Device{IP: ipString(ip), IPValue: ip}
	iface := e.ifaceFor(ip)

	// Network and broadcast addresses of attached networks are never hosts
	if iface != nil && iface.Prefix() <= 30 && (ip == iface.Network() || ip == iface.Broadcast()) {
		return
	}
	for _, own := range e.ifaces {
		if own.Address == ip {
			zero := 0.0
			host, _ := os.Hostname()
			d.Alive, d.IsSelf, d.DetectedBy, d.MAC, d.LatencyMs = true, true, []string{"local"}, own.MAC, &zero
			d.DNSName = cleanString(host, 120)
		}
	}

	// ARP runs alongside the other probes: it finds devices that block ping and all ports.
	var arpCh chan string
	if iface != nil && e.opt.UseARP && !d.IsSelf {
		arpCh = make(chan string, 1)
		src := iface.Address
		go func() { arpCh <- sysARP(e.ctx, ip, src) }()
	}

	// 1) Discovery: ICMP, then a handful of TCP ports (a refused connection counts as alive)
	if !d.Alive {
		if rtt, ok := sysPing(e.ctx, ip, e.opt.PingTimeout, e.opt.PingAttempts); ok {
			d.Alive, d.LatencyMs = true, &rtt
			d.DetectedBy = append(d.DetectedBy, "icmp")
		}
	}
	if e.cancelled() {
		return
	}
	states := map[uint16]int{}
	if !d.Alive {
		t0 := time.Now()
		states = tcpScan(e.ctx, ip, discoveryPorts, e.opt.PortTimeout)
		for _, s := range states {
			if s != portFiltered {
				ms := float64(time.Since(t0).Microseconds()) / 1000
				d.Alive, d.LatencyMs = true, &ms
				d.DetectedBy = append(d.DetectedBy, "tcp")
				break
			}
		}
	}
	if arpCh != nil {
		select {
		case mac := <-arpCh:
			if mac != "" {
				d.MAC = mac
				if !d.Alive {
					d.Alive = true
					d.DetectedBy = append(d.DetectedBy, "arp")
				}
			}
		case <-time.After(4 * time.Second):
		case <-e.ctx.Done():
		}
	}
	if !d.Alive || e.cancelled() {
		return
	}
	d.LastSeen = now()
	d.IsGateway = e.gateway != 0 && ip == e.gateway
	e.enrichVendor(&d)
	d.Kind = classify(&d)
	e.report(d)

	e.waitIfPaused()
	if e.cancelled() {
		return
	}

	// 2) Names – concurrently, each may take up to its timeout
	var wg sync.WaitGroup
	var dns, md string
	var nb netbiosInfo
	var nbOK bool
	if e.opt.ResolveDNS && !d.IsSelf {
		wg.Add(1)
		go func() { defer wg.Done(); dns = reverseDNS(e.ctx, ip) }()
	}
	if e.opt.ResolveNetBIOS && !d.IsSelf {
		wg.Add(1)
		go func() { defer wg.Done(); nb, nbOK = netbiosStatus(e.ctx, ip, 2*time.Second) }()
	}
	if e.opt.ResolveMDNS && !d.IsSelf {
		wg.Add(1)
		go func() { defer wg.Done(); md = mdnsName(e.ctx, ip, 1200*time.Millisecond) }()
	}

	// 3) Full port scan meanwhile
	var remaining []uint16
	for _, p := range e.opt.Ports {
		if _, known := states[p]; !known {
			remaining = append(remaining, p)
		}
	}
	for p, s := range tcpScan(e.ctx, ip, remaining, e.opt.PortTimeout) {
		states[p] = s
	}
	wg.Wait()
	if dns != "" {
		d.DNSName = dns
	}
	if nbOK {
		d.NetBIOSName, d.Workgroup = nb.name, nb.workgroup
		if d.MAC == "" {
			d.MAC = nb.mac
		}
	}
	d.MDNSName = md

	wanted := portSet(e.opt.Ports...)
	for p, s := range states {
		if s == portOpen && wanted[p] {
			d.Ports = append(d.Ports, OpenPort{Port: p, Proto: "tcp", Service: portName(p)})
		}
	}
	sort.Slice(d.Ports, func(i, j int) bool { return d.Ports[i].Port < d.Ports[j].Port })
	e.enrichVendor(&d)
	d.Kind = classify(&d)
	e.report(d)
	if e.cancelled() {
		return
	}

	// 4) Service details: banners and page titles
	changed := false
	const detailTimeout = 1500 * time.Millisecond
	for i := range d.Ports {
		if e.cancelled() {
			return
		}
		p := d.Ports[i].Port
		switch {
		case e.opt.FetchHTTPTitles && webPorts[p]:
			info, ok := httpProbe(e.ctx, ip, p, detailTimeout, false)
			if !ok { // some devices speak TLS on "plain" ports
				info, ok = httpProbe(e.ctx, ip, p, detailTimeout, true)
			}
			if ok {
				d.Ports[i].HTTPTitle, d.Ports[i].HTTPServer, changed = info.title, info.server, true
			}
		case e.opt.FetchHTTPTitles && tlsWebPorts[p]:
			if info, ok := httpProbe(e.ctx, ip, p, detailTimeout, true); ok {
				d.Ports[i].HTTPTitle, d.Ports[i].HTTPServer, changed = info.title, info.server, true
			}
		case e.opt.GrabBanners && bannerPorts[p]:
			if b := grabBanner(e.ctx, ip, p, detailTimeout); b != "" {
				d.Ports[i].Banner, changed = b, true
			}
		}
	}
	if changed {
		d.Kind = classify(&d)
		e.report(d)
	}
}

// lateNamePass gives devices without a name a second chance: retry NetBIOS and ask DNS
// servers found during the scan (domain controllers keep the PTR records).
func (e *Engine) lateNamePass() {
	e.mu.Lock()
	var dnsServers []uint32
	var unnamed []Device
	for _, d := range e.devices {
		if d.hasPort(53) && (d.hasPort(88) || d.hasPort(389) || d.IsGateway) {
			dnsServers = append(dnsServers, d.IPValue)
		}
		if d.DisplayName() == "" && !d.IsSelf {
			unnamed = append(unnamed, d)
		}
	}
	e.mu.Unlock()

	slots := make(chan struct{}, 16)
	var wg sync.WaitGroup
	for _, d := range unnamed {
		if e.cancelled() {
			break
		}
		slots <- struct{}{}
		wg.Add(1)
		go func(d Device) {
			defer func() { <-slots; wg.Done() }()
			changed := false
			if e.opt.ResolveNetBIOS {
				if nb, ok := netbiosStatus(e.ctx, d.IPValue, 2500*time.Millisecond); ok {
					d.NetBIOSName = nb.name
					if d.Workgroup == "" {
						d.Workgroup = nb.workgroup
					}
					changed = true
				}
			}
			if d.DisplayName() == "" && e.opt.ResolveDNS {
				for _, srv := range dnsServers {
					if srv == d.IPValue {
						continue
					}
					if n := dnsPTR(e.ctx, d.IPValue, srv, 1500*time.Millisecond); n != "" {
						d.DNSName, changed = n, true
						break
					}
				}
			}
			if changed && !e.cancelled() {
				d.Kind = classify(&d)
				e.report(d)
			}
		}(d)
	}
	wg.Wait()
}
