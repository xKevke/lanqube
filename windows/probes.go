package main

import (
	"context"
	"crypto/tls"
	"html"
	"io"
	"math/rand"
	"net"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	portFiltered = iota
	portOpen
	portClosed
)

// dialSlots caps the number of simultaneous connection attempts of the whole program.
var dialSlots = make(chan struct{}, 1500)

func dialTCP(ctx context.Context, ip uint32, port uint16, timeout time.Duration) (net.Conn, error) {
	select {
	case dialSlots <- struct{}{}:
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	defer func() { <-dialSlots }()
	d := net.Dialer{Timeout: timeout}
	return d.DialContext(ctx, "tcp4", net.JoinHostPort(ipString(ip), strconv.Itoa(int(port))))
}

// tcpScan tries all ports in parallel (at most 96 at a time per host).
func tcpScan(ctx context.Context, ip uint32, ports []uint16, timeout time.Duration) map[uint16]int {
	result := make(map[uint16]int, len(ports))
	var mu sync.Mutex
	var wg sync.WaitGroup
	slots := make(chan struct{}, 96)
	for _, p := range ports {
		if ctx.Err() != nil {
			break
		}
		slots <- struct{}{}
		wg.Add(1)
		go func(p uint16) {
			defer func() { <-slots; wg.Done() }()
			state := portFiltered
			conn, err := dialTCP(ctx, ip, p, timeout)
			if err == nil {
				conn.Close()
				state = portOpen
			} else if isConnRefused(err) {
				state = portClosed
			}
			mu.Lock()
			result[p] = state
			mu.Unlock()
		}(p)
	}
	wg.Wait()
	return result
}

func readSome(conn net.Conn, max int, total time.Duration, untilClose bool) []byte {
	conn.SetReadDeadline(time.Now().Add(total))
	if !untilClose {
		buf := make([]byte, max)
		n, _ := conn.Read(buf)
		return buf[:n]
	}
	data, _ := io.ReadAll(io.LimitReader(conn, int64(max)))
	return data
}

func asciiPrintable(s string, max int) string {
	var b strings.Builder
	for _, r := range s {
		if r >= 0x20 && r < 0x7F {
			b.WriteRune(r)
		}
		if b.Len() >= max {
			break
		}
	}
	return strings.TrimSpace(b.String())
}

// grabBanner reads the greeting of line based protocols (SSH, FTP, SMTP, …).
func grabBanner(ctx context.Context, ip uint32, port uint16, timeout time.Duration) string {
	conn, err := dialTCP(ctx, ip, port, timeout)
	if err != nil {
		return ""
	}
	defer conn.Close()
	data := readSome(conn, 512, timeout*3/2, false)
	if len(data) == 0 {
		return ""
	}
	if port == 3306 && len(data) > 5 { // MySQL handshake: version string at offset 5
		tail := data[5:]
		if i := strings.IndexByte(string(tail), 0); i >= 0 {
			tail = tail[:i]
		}
		if v := asciiPrintable(string(tail), 60); v != "" {
			return "MySQL " + v
		}
		return ""
	}
	line := string(data)
	if i := strings.IndexAny(line, "\r\n"); i >= 0 {
		line = line[:i]
	}
	return asciiPrintable(line, 160)
}

type httpInfo struct{ title, server string }

var titleRe = regexp.MustCompile(`(?is)<title[^>]*>(.*?)</title>`)

func extractTitle(body string) string {
	m := titleRe.FindStringSubmatch(body)
	if m == nil {
		return ""
	}
	t := html.UnescapeString(m[1])
	return cleanString(strings.Join(strings.Fields(t), " "), 120)
}

func parseHTTP(raw string) (httpInfo, bool) {
	var info httpInfo
	if !strings.HasPrefix(raw, "HTTP/") {
		return info, false
	}
	head, body := raw, ""
	if i := strings.Index(raw, "\r\n\r\n"); i >= 0 {
		head, body = raw[:i], raw[i+4:]
	}
	for _, l := range strings.Split(head, "\r\n")[1:] {
		if len(l) > 7 && strings.EqualFold(l[:7], "server:") {
			info.server = cleanString(l[7:], 120)
		}
	}
	info.title = extractTitle(body)
	return info, true
}

// httpProbe fetches "/" once and reads the page title and Server header.
//
// For HTTPS the certificate is deliberately not verified: devices in a LAN almost always
// use self-signed certificates. Nothing sensitive is sent (no credentials, no cookies),
// redirects are never followed and at most 64 KB are read.
func httpProbe(ctx context.Context, ip uint32, port uint16, timeout time.Duration, useTLS bool) (httpInfo, bool) {
	conn, err := dialTCP(ctx, ip, port, timeout)
	if err != nil {
		return httpInfo{}, false
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(timeout * 3))
	var rw net.Conn = conn
	if useTLS {
		tc := tls.Client(conn, &tls.Config{InsecureSkipVerify: true, MinVersion: tls.VersionTLS10}) // #nosec G402 – see comment above
		if err := tc.HandshakeContext(ctx); err != nil {
			return httpInfo{}, false
		}
		rw = tc
	}
	req := "GET / HTTP/1.0\r\nHost: " + ipString(ip) + "\r\nUser-Agent: Lanqube/" + appVersion + "\r\nAccept: text/html\r\nConnection: close\r\n\r\n"
	if _, err := rw.Write([]byte(req)); err != nil {
		return httpInfo{}, false
	}
	data, _ := io.ReadAll(io.LimitReader(rw, 64*1024))
	if len(data) == 0 {
		return httpInfo{}, false
	}
	return parseHTTP(strings.ToValidUTF8(string(data), ""))
}

// ---------- Names ----------

func reverseDNS(ctx context.Context, ip uint32) string {
	c, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	names, err := net.DefaultResolver.LookupAddr(c, ipString(ip))
	if err != nil || len(names) == 0 {
		return ""
	}
	n := cleanString(strings.TrimSuffix(names[0], "."), 200)
	if n == ipString(ip) {
		return ""
	}
	return n
}

// udpExchange sends one datagram to ip:port and waits for the answer from exactly that
// peer (connected socket, so nothing else is accepted and no listening port is opened).
func udpExchange(ctx context.Context, ip uint32, port int, payload []byte, timeout time.Duration, attempts int) []byte {
	conn, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: u32ToIP(ip), Port: port})
	if err != nil {
		return nil
	}
	defer conn.Close()
	buf := make([]byte, 2048)
	per := timeout / time.Duration(attempts)
	for i := 0; i < attempts && ctx.Err() == nil; i++ {
		if _, err := conn.Write(payload); err != nil {
			return nil
		}
		conn.SetReadDeadline(time.Now().Add(per))
		if n, err := conn.Read(buf); err == nil && n > 0 {
			return buf[:n]
		}
	}
	return nil
}

func ptrQuery(ip uint32, qclass uint16, recursion bool) []byte {
	tid := uint16(rand.Intn(0xFFFF) + 1)
	flags := byte(0)
	if recursion {
		flags = 1
	}
	q := []byte{byte(tid >> 8), byte(tid), flags, 0, 0, 1, 0, 0, 0, 0, 0, 0}
	for _, l := range []string{strconv.Itoa(int(ip & 255)), strconv.Itoa(int(ip >> 8 & 255)), strconv.Itoa(int(ip >> 16 & 255)), strconv.Itoa(int(ip >> 24 & 255)), "in-addr", "arpa"} {
		q = append(q, byte(len(l)))
		q = append(q, l...)
	}
	return append(q, 0, 0, 12, byte(qclass>>8), byte(qclass))
}

func dnsSkipName(b []byte, o int) int {
	for o < len(b) {
		l := int(b[o])
		if l == 0 {
			return o + 1
		}
		if l&0xC0 == 0xC0 {
			return o + 2
		}
		o += l + 1
	}
	return o
}

func dnsReadName(b []byte, o int) string {
	var parts []string
	for jumps := 0; o < len(b); {
		l := int(b[o])
		if l == 0 {
			break
		}
		if l&0xC0 == 0xC0 {
			if o+1 >= len(b) || jumps >= 16 {
				return ""
			}
			o = (l&0x3F)<<8 | int(b[o+1])
			jumps++
			continue
		}
		if o+1+l > len(b) {
			return ""
		}
		parts = append(parts, string(b[o+1:o+1+l]))
		o += l + 1
	}
	return strings.Join(parts, ".")
}

func parsePTR(r []byte) string {
	if len(r) <= 12 {
		return ""
	}
	qd, an := int(r[4])<<8|int(r[5]), int(r[6])<<8|int(r[7])
	off := 12
	for i := 0; i < qd && off < len(r); i++ {
		off = dnsSkipName(r, off) + 4
	}
	for i := 0; i < an; i++ {
		off = dnsSkipName(r, off)
		if off+10 > len(r) {
			return ""
		}
		typ := int(r[off])<<8 | int(r[off+1])
		rdlen := int(r[off+8])<<8 | int(r[off+9])
		off += 10
		if typ == 12 {
			return cleanString(strings.TrimSuffix(dnsReadName(r, off), "."), 200)
		}
		off += rdlen
	}
	return ""
}

// mdnsName asks the device itself (unicast, "QU" question) for its Bonjour name.
func mdnsName(ctx context.Context, ip uint32, timeout time.Duration) string {
	return parsePTR(udpExchange(ctx, ip, 5353, ptrQuery(ip, 0x8001, false), timeout, 1))
}

// dnsPTR asks a specific DNS server (e.g. the domain controller) for the PTR record.
func dnsPTR(ctx context.Context, ip, server uint32, timeout time.Duration) string {
	r := udpExchange(ctx, server, 53, ptrQuery(ip, 1, true), timeout, 2)
	if len(r) <= 3 || r[3]&0x0F != 0 {
		return ""
	}
	return parsePTR(r)
}

type netbiosInfo struct{ name, workgroup, mac string }

// netbiosStatus sends a NetBIOS node status request (UDP 137) – Windows/Samba computer name.
func netbiosStatus(ctx context.Context, ip uint32, timeout time.Duration) (netbiosInfo, bool) {
	tid := uint16(rand.Intn(0xFFFF) + 1)
	q := []byte{byte(tid >> 8), byte(tid), 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0x20}
	raw := append([]byte{0x2A}, make([]byte, 15)...)
	for _, b := range raw {
		q = append(q, 0x41+(b>>4), 0x41+(b&0x0F))
	}
	q = append(q, 0, 0, 0x21, 0, 1)

	var info netbiosInfo
	r := udpExchange(ctx, ip, 137, q, timeout, 2)
	if len(r) <= 57 {
		return info, false
	}
	count, off := int(r[56]), 57
	for i := 0; i < count; i++ {
		if off+18 > len(r) {
			break
		}
		name := cleanString(asciiPrintable(string(r[off:off+15]), 15), 15)
		suffix := r[off+15]
		group := r[off+16]&0x80 != 0
		if suffix == 0 && !group && info.name == "" {
			info.name = name
		}
		if suffix == 0 && group && info.workgroup == "" {
			info.workgroup = name
		}
		off += 18
	}
	if off+6 <= len(r) {
		mac := r[off : off+6]
		for _, b := range mac {
			if b != 0 {
				info.mac = formatMAC(mac)
				break
			}
		}
	}
	return info, info.name != "" || info.workgroup != ""
}

// ---------- Wake-on-LAN ----------

func wakeOnLAN(mac string, broadcast uint32) bool {
	m := macBytes(mac)
	if m == nil {
		return false
	}
	pkt := []byte{0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF}
	for i := 0; i < 16; i++ {
		pkt = append(pkt, m...)
	}
	ok := false
	for _, port := range []int{9, 7} {
		conn, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: u32ToIP(broadcast), Port: port})
		if err != nil {
			continue
		}
		if _, err := conn.Write(pkt); err == nil {
			ok = true
		}
		conn.Close()
	}
	return ok
}
