package main

import (
	"encoding/json"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"
)

const (
	appName      = "Lanqube"
	websiteURL   = "https://www.wesolve-it.de/"
	maxAddresses = 65536
)

// appVersion is overwritten by the build script (-ldflags "-X main.appVersion=…").
var appVersion = "1.0.0"

// JTime is written as ISO 8601 without fractional seconds, the format the macOS app reads.
type JTime struct{ time.Time }

func (t JTime) MarshalJSON() ([]byte, error) {
	return json.Marshal(t.UTC().Format("2006-01-02T15:04:05Z"))
}

func (t *JTime) UnmarshalJSON(b []byte) error {
	var s string
	if err := json.Unmarshal(b, &s); err != nil {
		return err
	}
	v, err := time.Parse(time.RFC3339, s)
	if err != nil {
		return err
	}
	t.Time = v
	return nil
}

func now() *JTime { return &JTime{time.Now()} }

type OpenPort struct {
	Port       uint16 `json:"port"`
	Proto      string `json:"protocol"`
	Service    string `json:"service"`
	Banner     string `json:"banner,omitempty"`
	HTTPTitle  string `json:"httpTitle,omitempty"`
	HTTPServer string `json:"httpServer,omitempty"`
}

// Device uses the same JSON layout as the macOS app, so scans can be exchanged.
type Device struct {
	IP             string     `json:"ip"`
	IPValue        uint32     `json:"ipValue"`
	Alive          bool       `json:"alive"`
	LatencyMs      *float64   `json:"latencyMs,omitempty"`
	DetectedBy     []string   `json:"detectedBy"`
	MAC            string     `json:"mac,omitempty"`
	Vendor         string     `json:"vendor,omitempty"`
	RandomizedMAC  bool       `json:"randomizedMAC"`
	DNSName        string     `json:"dnsName,omitempty"`
	MDNSName       string     `json:"mdnsName,omitempty"`
	NetBIOSName    string     `json:"netbiosName,omitempty"`
	LLMNRName      string     `json:"llmnrName,omitempty"`
	Workgroup      string     `json:"workgroup,omitempty"`
	CustomName     string     `json:"customName,omitempty"`
	RememberedName string     `json:"rememberedName,omitempty"`
	Ports          []OpenPort `json:"ports"`
	Shares         []string   `json:"shares"`
	Kind           string     `json:"kind"`
	IsGateway      bool       `json:"isGateway"`
	IsSelf         bool       `json:"isSelf"`
	LastSeen       *JTime     `json:"lastSeen,omitempty"`
}

// normalize guarantees non-nil slices (the macOS decoder rejects null).
func (d *Device) normalize() {
	if d.DetectedBy == nil {
		d.DetectedBy = []string{}
	}
	if d.Ports == nil {
		d.Ports = []OpenPort{}
	}
	if d.Shares == nil {
		d.Shares = []string{}
	}
	if d.Kind == "" {
		d.Kind = "unknown"
	}
}

func (d *Device) DiscoveredName() string {
	switch {
	case d.NetBIOSName != "":
		return d.NetBIOSName
	case d.LLMNRName != "":
		return d.LLMNRName
	case d.MDNSName != "":
		return strings.ReplaceAll(d.MDNSName, ".local", "")
	default:
		return d.DNSName
	}
}

func (d *Device) DisplayName() string {
	if d.CustomName != "" {
		return d.CustomName
	}
	if n := d.DiscoveredName(); n != "" {
		return n
	}
	return d.RememberedName
}

// FavoriteKey is the MAC when known and not randomised, otherwise the IP.
func (d *Device) FavoriteKey() string {
	if d.MAC != "" && !d.RandomizedMAC {
		return d.MAC
	}
	return d.IP
}

func (d *Device) hasPort(p uint16) bool {
	for _, o := range d.Ports {
		if o.Port == p {
			return true
		}
	}
	return false
}

type ScanStats struct {
	Scanned   int `json:"scanned"`
	Alive     int `json:"alive"`
	Dead      int `json:"dead"`
	OpenPorts int `json:"openPorts"`
}

type ScanRecord struct {
	ID            string    `json:"id"`
	App           string    `json:"app"`
	FormatVersion int       `json:"formatVersion"`
	Range         string    `json:"range"`
	StartedAt     JTime     `json:"startedAt"`
	FinishedAt    *JTime    `json:"finishedAt,omitempty"`
	Host          string    `json:"host"`
	Stats         ScanStats `json:"stats"`
	Devices       []Device  `json:"devices"`
}

type ScanOptions struct {
	Ports           []uint16
	PingTimeout     time.Duration
	PingAttempts    int
	PortTimeout     time.Duration
	Concurrency     int
	ResolveDNS      bool
	ResolveNetBIOS  bool
	ResolveMDNS     bool
	GrabBanners     bool
	FetchHTTPTitles bool
	UseARP          bool
}

func defaultOptions() ScanOptions {
	return ScanOptions{
		Ports: defaultPorts, PingTimeout: 800 * time.Millisecond, PingAttempts: 2, PortTimeout: 800 * time.Millisecond,
		Concurrency: 64, ResolveDNS: true, ResolveNetBIOS: true, ResolveMDNS: true, GrabBanners: true, FetchHTTPTitles: true, UseARP: true,
	}
}

// ---------- IPv4 ----------

func parseIPv4(s string) (uint32, bool) {
	parts := strings.Split(strings.TrimSpace(s), ".")
	if len(parts) != 4 {
		return 0, false
	}
	var v uint32
	for _, p := range parts {
		if p == "" || len(p) > 3 {
			return 0, false
		}
		o, err := strconv.ParseUint(p, 10, 32)
		if err != nil || o > 255 {
			return 0, false
		}
		v = v<<8 | uint32(o)
	}
	return v, true
}

func ipString(v uint32) string {
	return fmt.Sprintf("%d.%d.%d.%d", v>>24&255, v>>16&255, v>>8&255, v&255)
}

// isPrivateIP: RFC 1918, link-local, CGNAT and loopback – not routed on the public internet.
func isPrivateIP(v uint32) bool {
	return v>>24 == 10 || v>>20 == 0xAC1 || v>>16 == 0xC0A8 || v>>16 == 0xA9FE || v>>22 == 0x191 || v>>24 == 127
}

type rangeError string

func (e rangeError) Error() string { return string(e) }

// parseRange accepts "192.168.1.0 - 192.168.1.255", "192.168.1.1-100", "10.0.0.0/24",
// single addresses and comma separated combinations.
func parseRange(text string) ([]uint32, error) {
	tokens := strings.FieldsFunc(text, func(r rune) bool { return r == ',' || r == ';' || r == '\n' })
	var result []uint32
	seen := map[uint32]bool{}
	for _, tok := range tokens {
		tok = strings.TrimSpace(tok)
		if tok == "" {
			continue
		}
		lo, hi, err := rangeBounds(tok)
		if err != nil {
			return nil, err
		}
		count := int(hi-lo) + 1
		if len(result)+count > maxAddresses {
			return nil, rangeError(fmt.Sprintf("Bereich zu groß (%d Adressen, max. 65.536)", len(result)+count))
		}
		for v := lo; ; v++ {
			if !seen[v] {
				seen[v] = true
				result = append(result, v)
			}
			if v == hi {
				break
			}
		}
	}
	if len(result) == 0 {
		return nil, rangeError("Bitte einen IP-Bereich eingeben")
	}
	return result, nil
}

func rangeBounds(tok string) (uint32, uint32, error) {
	bad := rangeError("Ungültiger Bereich: „" + cleanString(tok, 60) + "“")
	if strings.Contains(tok, "/") {
		p := strings.Split(tok, "/")
		if len(p) != 2 {
			return 0, 0, bad
		}
		base, ok := parseIPv4(p[0])
		bits, err := strconv.Atoi(strings.TrimSpace(p[1]))
		if !ok || err != nil || bits < 0 || bits > 32 {
			return 0, 0, bad
		}
		var mask uint32
		if bits > 0 {
			mask = ^uint32(0) << (32 - bits)
		}
		net := base & mask
		bc := net | ^mask
		if bits <= 30 {
			return net + 1, bc - 1, nil
		}
		return net, bc, nil
	}
	if strings.Contains(tok, "-") {
		p := strings.SplitN(tok, "-", 2)
		lo, ok := parseIPv4(p[0])
		if !ok {
			return 0, 0, bad
		}
		hi, full := parseIPv4(p[1])
		if !full {
			tail := strings.Split(strings.TrimSpace(p[1]), ".")
			if len(tail) < 1 || len(tail) > 3 {
				return 0, 0, bad
			}
			octs := []uint32{lo >> 24 & 255, lo >> 16 & 255, lo >> 8 & 255, lo & 255}
			for i, t := range tail {
				o, err := strconv.ParseUint(t, 10, 32)
				if err != nil || o > 255 {
					return 0, 0, bad
				}
				octs[4-len(tail)+i] = uint32(o)
			}
			hi = octs[0]<<24 | octs[1]<<16 | octs[2]<<8 | octs[3]
		}
		if hi < lo {
			return 0, 0, bad
		}
		return lo, hi, nil
	}
	v, ok := parseIPv4(tok)
	if !ok {
		return 0, 0, bad
	}
	return v, v, nil
}

// ---------- MAC ----------

func formatMAC(b []byte) string {
	parts := make([]string, len(b))
	for i, x := range b {
		parts[i] = fmt.Sprintf("%02X", x)
	}
	return strings.Join(parts, ":")
}

func macBytes(mac string) []byte {
	parts := strings.FieldsFunc(mac, func(r rune) bool { return r == ':' || r == '-' })
	if len(parts) != 6 {
		return nil
	}
	out := make([]byte, 6)
	for i, p := range parts {
		if len(p) != 2 {
			return nil
		}
		v, err := strconv.ParseUint(p, 16, 8)
		if err != nil {
			return nil
		}
		out[i] = byte(v)
	}
	return out
}

func normalizeMAC(mac string) string {
	if b := macBytes(mac); b != nil {
		return formatMAC(b)
	}
	return ""
}

func isRandomizedMAC(mac string) bool {
	b := macBytes(mac)
	return b != nil && b[0]&0x02 != 0
}

// ---------- Ports ----------

var portServices = map[uint16]string{
	20: "FTP-Data", 21: "FTP", 22: "SSH", 23: "Telnet", 25: "SMTP", 53: "DNS",
	67: "DHCP", 69: "TFTP", 80: "HTTP", 81: "HTTP", 88: "Kerberos", 110: "POP3",
	111: "RPC", 119: "NNTP", 123: "NTP", 135: "MS-RPC", 137: "NetBIOS", 139: "NetBIOS/SMB",
	143: "IMAP", 161: "SNMP", 179: "BGP", 389: "LDAP", 443: "HTTPS", 445: "SMB",
	465: "SMTPS", 500: "IKE", 515: "LPD", 548: "AFP", 554: "RTSP", 587: "SMTP Submission",
	623: "IPMI", 631: "IPP", 636: "LDAPS", 873: "rsync", 902: "VMware", 993: "IMAPS",
	995: "POP3S", 1080: "SOCKS", 1194: "OpenVPN", 1433: "MS SQL", 1521: "Oracle",
	1723: "PPTP", 1883: "MQTT", 1900: "UPnP", 2049: "NFS", 2375: "Docker", 2376: "Docker TLS",
	3000: "HTTP (Dev)", 3128: "Proxy", 3306: "MySQL", 3389: "RDP", 3689: "DAAP",
	4443: "HTTPS-Alt", 5000: "HTTP / Synology", 5001: "HTTPS / Synology", 5060: "SIP",
	5061: "SIP TLS", 5222: "XMPP", 5353: "mDNS", 5432: "PostgreSQL", 5555: "ADB",
	5900: "VNC", 5901: "VNC", 5985: "WinRM", 5986: "WinRM HTTPS", 6379: "Redis",
	6443: "Kubernetes", 7000: "AirPlay", 7547: "TR-069", 8000: "HTTP-Alt", 8008: "HTTP-Alt",
	8009: "AJP / Chromecast", 8080: "HTTP-Proxy", 8081: "HTTP-Alt", 8123: "Home Assistant",
	8443: "HTTPS-Alt", 8883: "MQTT TLS", 8888: "HTTP-Alt", 9000: "HTTP-Alt", 9090: "HTTP-Alt",
	9100: "Druck (RAW)", 9200: "Elasticsearch", 9443: "HTTPS-Alt", 10000: "Webmin",
	11211: "Memcached", 27017: "MongoDB", 32400: "Plex", 49152: "UPnP", 62078: "iPhone Sync",
}

var defaultPorts = []uint16{
	21, 22, 23, 25, 53, 80, 81, 88, 110, 111, 135, 139, 143, 389, 443, 445, 515, 548, 554,
	631, 873, 993, 995, 1433, 1521, 1723, 1883, 2049, 3000, 3306, 3389, 5000, 5001, 5060,
	5432, 5900, 5985, 6379, 7000, 8000, 8008, 8009, 8080, 8081, 8123, 8443, 8888, 9000,
	9100, 9200, 10000, 27017, 32400, 62078,
}

var webOnlyPorts = []uint16{22, 80, 443, 445, 3389, 5900, 8080, 8443}
var discoveryPorts = []uint16{80, 443, 22, 445, 139, 135, 3389, 62078, 5000, 8080, 53, 9100}

func portSet(list ...uint16) map[uint16]bool {
	m := map[uint16]bool{}
	for _, p := range list {
		m[p] = true
	}
	return m
}

var (
	webPorts    = portSet(80, 81, 3000, 5000, 8000, 8008, 8080, 8081, 8123, 8888, 9000, 9090, 10000, 32400)
	tlsWebPorts = portSet(443, 4443, 5001, 8443, 9443, 5986)
	bannerPorts = portSet(21, 22, 23, 25, 110, 143, 587, 3306, 5900, 5901)
)

func portName(p uint16) string {
	if s, ok := portServices[p]; ok {
		return s
	}
	return fmt.Sprintf("TCP %d", p)
}

// parsePorts turns "22, 80-90, 443" into a sorted, de-duplicated list.
func parsePorts(text string) []uint16 {
	set := map[uint16]bool{}
	for _, tok := range strings.FieldsFunc(text, func(r rune) bool { return strings.ContainsRune(",; \n\t\r", r) }) {
		bits := strings.Split(tok, "-")
		if len(bits) == 2 {
			a, e1 := strconv.ParseUint(bits[0], 10, 16)
			b, e2 := strconv.ParseUint(bits[1], 10, 16)
			if e1 == nil && e2 == nil && a > 0 && a <= b {
				for p := a; p <= b; p++ {
					set[uint16(p)] = true
				}
			}
		} else if p, err := strconv.ParseUint(tok, 10, 16); err == nil && p > 0 {
			set[uint16(p)] = true
		}
	}
	out := make([]uint16, 0, len(set))
	for p := range set {
		out = append(out, p)
	}
	sort.Slice(out, func(i, j int) bool { return out[i] < out[j] })
	return out
}

func formatPorts(ports []uint16) string {
	s := append([]uint16(nil), ports...)
	sort.Slice(s, func(i, j int) bool { return s[i] < s[j] })
	var parts []string
	for i := 0; i < len(s); {
		j := i
		for j+1 < len(s) && s[j+1] == s[j]+1 {
			j++
		}
		if j-i >= 2 {
			parts = append(parts, fmt.Sprintf("%d-%d", s[i], s[j]))
		} else {
			for k := i; k <= j; k++ {
				parts = append(parts, strconv.Itoa(int(s[k])))
			}
		}
		i = j + 1
	}
	return strings.Join(parts, ", ")
}

// ---------- Text hygiene ----------

// cleanString removes control characters and limits the length. Everything a device
// reports about itself and everything read from files goes through here.
func cleanString(s string, max int) string {
	var b strings.Builder
	n := 0
	for _, r := range s {
		if r == unicode.ReplacementChar || unicode.IsControl(r) || unicode.Is(unicode.Cf, r) {
			continue
		}
		b.WriteRune(r)
		n++
		if n >= max {
			break
		}
	}
	return strings.TrimSpace(b.String())
}

// sanitizeRecord normalises a record that came from disk or from an import.
func sanitizeRecord(rec *ScanRecord) {
	rec.ID = cleanID(rec.ID)
	rec.App = cleanString(rec.App, 40)
	if rec.App == "" {
		rec.App = appName
	}
	rec.Range = cleanString(rec.Range, 400)
	rec.Host = cleanString(rec.Host, 120)
	if len(rec.Devices) > maxAddresses {
		rec.Devices = rec.Devices[:maxAddresses]
	}
	seen := map[uint32]bool{}
	out := rec.Devices[:0]
	for _, d := range rec.Devices {
		v, ok := parseIPv4(d.IP)
		if !ok || seen[v] {
			continue
		}
		seen[v] = true
		sanitizeDevice(&d, v)
		out = append(out, d)
	}
	rec.Devices = out
	if rec.Devices == nil {
		rec.Devices = []Device{}
	}
}

func sanitizeDevice(d *Device, v uint32) {
	d.IPValue, d.IP = v, ipString(v)
	d.MAC = normalizeMAC(d.MAC)
	d.Vendor = cleanString(d.Vendor, 200)
	d.DNSName, d.MDNSName = cleanString(d.DNSName, 200), cleanString(d.MDNSName, 200)
	d.NetBIOSName, d.LLMNRName = cleanString(d.NetBIOSName, 200), cleanString(d.LLMNRName, 200)
	d.Workgroup, d.CustomName = cleanString(d.Workgroup, 200), cleanString(d.CustomName, 200)
	d.RememberedName = cleanString(d.RememberedName, 200)
	if !validKinds[d.Kind] {
		d.Kind = "unknown"
	}
	det := []string{}
	for i, s := range d.DetectedBy {
		if i >= 8 {
			break
		}
		if s = cleanString(s, 20); s != "" {
			det = append(det, s)
		}
	}
	d.DetectedBy = det
	shares := []string{}
	for i, s := range d.Shares {
		if i >= 200 {
			break
		}
		if s = cleanString(s, 120); s != "" {
			shares = append(shares, s)
		}
	}
	d.Shares = shares
	ports := []OpenPort{}
	seen := map[uint16]bool{}
	for _, p := range d.Ports {
		if p.Port == 0 || seen[p.Port] {
			continue
		}
		seen[p.Port] = true
		p.Proto = cleanString(p.Proto, 8)
		if p.Proto == "" {
			p.Proto = "tcp"
		}
		if p.Service = cleanString(p.Service, 60); p.Service == "" {
			p.Service = portName(p.Port)
		}
		p.Banner, p.HTTPTitle, p.HTTPServer = cleanString(p.Banner, 200), cleanString(p.HTTPTitle, 200), cleanString(p.HTTPServer, 200)
		ports = append(ports, p)
	}
	sort.Slice(ports, func(i, j int) bool { return ports[i].Port < ports[j].Port })
	d.Ports = ports
}

// cleanID keeps only what a UUID may contain, so an ID can safely be used as a file name.
func cleanID(id string) string {
	var b strings.Builder
	for _, r := range id {
		if (r >= '0' && r <= '9') || (r >= 'a' && r <= 'f') || (r >= 'A' && r <= 'F') || r == '-' {
			b.WriteRune(unicode.ToUpper(r))
		}
	}
	s := b.String()
	if len(s) != 36 {
		return newUUID()
	}
	return s
}

// ---------- Classification ----------

var validKinds = map[string]bool{
	"thisMac": true, "router": true, "computer": true, "mac": true, "windows": true, "linux": true, "server": true, "nas": true,
	"printer": true, "phone": true, "tv": true, "camera": true, "iot": true, "networkGear": true, "unknown": true,
}

func containsAny(s string, words ...string) bool {
	for _, w := range words {
		if strings.Contains(s, w) {
			return true
		}
	}
	return false
}

func classify(d *Device) string {
	if d.IsSelf {
		return "thisMac"
	}
	if d.IsGateway {
		return "router"
	}
	has := d.hasPort
	v := strings.ToLower(d.Vendor)
	name := strings.ToLower(d.DisplayName() + " " + d.DNSName)
	var tb strings.Builder
	for _, p := range d.Ports {
		tb.WriteString(p.HTTPTitle + " " + p.HTTPServer + " ")
	}
	titles := strings.ToLower(tb.String())

	switch {
	case has(9100) || has(515) || containsAny(name+" "+titles, "printer", "laserjet", "officejet", "drucker", "brother", "epson", "kyocera", "canon", "lexmark", "ricoh", "xerox"):
		return "printer"
	case containsAny(v+" "+name+" "+titles, "synology", "qnap", "diskstation", "nas", "truenas", "unraid", "asustor", "wd my cloud") || (has(5000) && has(5001)):
		return "nas"
	case has(554) || containsAny(v+" "+name+" "+titles, "hikvision", "dahua", "axis comm", "reolink", "camera", "kamera", "ubiquiti protect"):
		return "camera"
	case has(62078) || containsAny(name, "iphone", "ipad", "android", "galaxy", "pixel"):
		return "phone"
	case containsAny(name+" "+titles, "appletv", "apple-tv", "sonos", "roku", "chromecast", "fire tv", "samsung tv", "lg webos", "bravia") || has(8009):
		return "tv"
	case containsAny(v+" "+name+" "+titles, "cisco", "juniper", "aruba", "netgear", "tp-link", "ubiquiti", "mikrotik", "zyxel", "d-link", "lancom", "hewlett packard enterprise", "avm", "fritz", "switch", "access point"):
		return "networkGear"
	case containsAny(v+" "+name, "espressif", "tuya", "shelly", "sonoff", "raspberry", "arduino", "philips lighting", "signify", "homematic", "nest", "ecobee"):
		if strings.Contains(v, "raspberry") {
			return "linux"
		}
		return "iot"
	case has(3389) || has(135) || (has(445) && d.NetBIOSName != "" && !strings.Contains(v, "apple")):
		if has(1433) || has(88) || has(389) {
			return "server"
		}
		return "windows"
	case strings.Contains(v, "apple") || has(548) || (strings.HasSuffix(d.MDNSName, ".local") && has(22) && has(5900)):
		return "mac"
	case has(22):
		if len(d.Ports) >= 4 {
			return "server"
		}
		return "linux"
	case has(80) || has(443):
		return "iot"
	case containsAny(v, "vmware", "parallels", "proxmox"):
		return "server"
	case len(d.Ports) == 0:
		return "unknown"
	}
	return "computer"
}
