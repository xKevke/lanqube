package main

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

const maxImportBytes = 64 * 1024 * 1024

type Settings struct {
	PortPreset      string  `json:"portPreset"`
	CustomPorts     string  `json:"customPorts"`
	Concurrency     int     `json:"concurrency"`
	PingTimeout     float64 `json:"pingTimeout"`
	PingAttempts    int     `json:"pingAttempts"`
	PortTimeout     float64 `json:"portTimeout"`
	ResolveDNS      bool    `json:"resolveDNS"`
	ResolveNetBIOS  bool    `json:"resolveNetBIOS"`
	ResolveMDNS     bool    `json:"resolveMDNS"`
	UseARP          bool    `json:"useARP"`
	FetchHTTPTitles bool    `json:"fetchHTTPTitles"`
	GrabBanners     bool    `json:"grabBanners"`
}

func defaultSettings() Settings {
	return Settings{PortPreset: "standard", CustomPorts: formatPorts(defaultPorts), Concurrency: 64, PingTimeout: 0.8, PingAttempts: 2,
		PortTimeout: 0.8, ResolveDNS: true, ResolveNetBIOS: true, ResolveMDNS: true, UseARP: true, FetchHTTPTitles: true, GrabBanners: true}
}

func clampF(v, lo, hi float64) float64 {
	if v != v || v < lo { // NaN or too small
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

func clampI(v, lo, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// clean forces every value into its allowed range, whatever the file or the UI delivered.
func (s *Settings) clean() {
	switch s.PortPreset {
	case "standard", "web", "wellKnown", "custom":
	default:
		s.PortPreset = "standard"
	}
	if len(s.CustomPorts) > 4000 {
		s.CustomPorts = s.CustomPorts[:4000]
	}
	s.CustomPorts = cleanString(s.CustomPorts, 4000)
	s.Concurrency = clampI(s.Concurrency, 8, 256)
	s.PingAttempts = clampI(s.PingAttempts, 1, 5)
	s.PingTimeout = clampF(s.PingTimeout, 0.2, 3)
	s.PortTimeout = clampF(s.PortTimeout, 0.2, 3)
}

func presetPorts(name, custom string) []uint16 {
	switch name {
	case "web":
		return webOnlyPorts
	case "wellKnown":
		out := make([]uint16, 1024)
		for i := range out {
			out[i] = uint16(i + 1)
		}
		return out
	case "custom":
		if p := parsePorts(custom); len(p) > 0 {
			return p
		}
	}
	return defaultPorts
}

func (s Settings) options() ScanOptions {
	o := defaultOptions()
	o.Ports = presetPorts(s.PortPreset, s.CustomPorts)
	o.Concurrency, o.PingAttempts = s.Concurrency, s.PingAttempts
	o.PingTimeout, o.PortTimeout = secs(s.PingTimeout), secs(s.PortTimeout)
	o.ResolveDNS, o.ResolveNetBIOS, o.ResolveMDNS = s.ResolveDNS, s.ResolveNetBIOS, s.ResolveMDNS
	o.UseARP, o.FetchHTTPTitles, o.GrabBanners = s.UseARP, s.FetchHTTPTitles, s.GrabBanners
	return o
}

type Favorite struct {
	Key    string `json:"key"`
	Device Device `json:"device"`
}

type nameStore struct {
	Custom map[string]string `json:"custom"`
	Known  map[string]string `json:"known"`
}

// Store keeps settings, favourites, names and the scan history in the user's profile.
// All files are private to the user (0600) and written atomically.
type Store struct {
	dir string
}

func newStore() *Store {
	base, err := os.UserConfigDir()
	if err != nil {
		base = os.TempDir()
	}
	s := &Store{dir: filepath.Join(base, appName)}
	os.MkdirAll(filepath.Join(s.dir, "History"), 0o700)
	return s
}

func (s *Store) readJSON(name string, v any) bool {
	f, err := os.Open(filepath.Join(s.dir, name))
	if err != nil {
		return false
	}
	defer f.Close()
	if st, err := f.Stat(); err != nil || st.Size() > maxImportBytes {
		return false
	}
	return json.NewDecoder(f).Decode(v) == nil
}

func (s *Store) writeJSON(name string, v any) error {
	data, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	return writeFileAtomic(filepath.Join(s.dir, name), data)
}

func writeFileAtomic(path string, data []byte) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), ".tmp-*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	_, werr := tmp.Write(data)
	cerr := tmp.Close()
	if werr != nil || cerr != nil {
		os.Remove(name)
		return errors.Join(werr, cerr)
	}
	os.Chmod(name, 0o600)
	if err := os.Rename(name, path); err != nil {
		os.Remove(name)
		return err
	}
	return nil
}

// readRecord loads and sanitises a scan file (history entry or import).
func readRecord(path string) (ScanRecord, error) {
	var rec ScanRecord
	st, err := os.Stat(path)
	if err != nil {
		return rec, err
	}
	if st.Size() > maxImportBytes {
		return rec, errors.New("Datei ist zu groß")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return rec, err
	}
	if err := json.Unmarshal(data, &rec); err != nil {
		return rec, errors.New("keine gültige Lanqube-Scan-Datei")
	}
	sanitizeRecord(&rec)
	return rec, nil
}

func (s *Store) loadHistory() []ScanRecord {
	entries, _ := os.ReadDir(filepath.Join(s.dir, "History"))
	var list []ScanRecord
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".json") {
			continue
		}
		if rec, err := readRecord(filepath.Join(s.dir, "History", e.Name())); err == nil {
			list = append(list, rec)
		}
	}
	sort.Slice(list, func(i, j int) bool { return list[i].StartedAt.After(list[j].StartedAt.Time) })
	return list
}

func (s *Store) saveRecord(rec ScanRecord) error {
	return s.writeJSON(filepath.Join("History", cleanID(rec.ID)+".json"), rec)
}

func (s *Store) deleteRecord(id string) {
	os.Remove(filepath.Join(s.dir, "History", cleanID(id)+".json"))
}

// ---------- Export ----------

func exportJSON(rec ScanRecord) ([]byte, error) {
	for i := range rec.Devices {
		rec.Devices[i].normalize()
	}
	return json.MarshalIndent(rec, "", "  ")
}

var kindLabels = map[string]string{
	"thisMac": "Dieser Computer", "router": "Router / Gateway", "computer": "Computer", "mac": "Mac", "windows": "Windows-PC",
	"linux": "Linux / Unix", "server": "Server", "nas": "NAS", "printer": "Drucker", "phone": "Smartphone / Tablet",
	"tv": "TV / Medien", "camera": "Kamera", "iot": "IoT-Gerät", "networkGear": "Netzwerkgerät", "unknown": "Unbekannt",
}

// exportCSV writes a semicolon separated table for Excel (UTF-8 with BOM).
// Cells that start with = + - @ are defused, otherwise a device could plant a formula
// through its name or banner ("CSV injection").
func exportCSV(rec ScanRecord) []byte {
	q := func(s string) string {
		s = strings.NewReplacer("\r", " ", "\n", " ").Replace(s)
		if s != "" && strings.ContainsRune("=+-@\t", rune(s[0])) {
			s = "'" + s
		}
		return `"` + strings.ReplaceAll(s, `"`, `""`) + `"`
	}
	var b strings.Builder
	b.WriteString("\xEF\xBB\xBFStatus;Name;IP;Hersteller;MAC;Typ;Latenz (ms);Offene Ports;DNS;NetBIOS;LLMNR;mDNS;Arbeitsgruppe;Freigaben\r\n")
	for _, d := range rec.Devices {
		lat := ""
		if d.LatencyMs != nil {
			lat = strings.Replace(strconvF(*d.LatencyMs), ".", ",", 1)
		}
		ports := make([]uint16, len(d.Ports))
		for i, p := range d.Ports {
			ports[i] = p.Port
		}
		cols := []string{"online", d.DisplayName(), d.IP, d.Vendor, d.MAC, kindLabels[d.Kind], lat, formatPorts(ports),
			d.DNSName, d.NetBIOSName, d.LLMNRName, d.MDNSName, d.Workgroup, strings.Join(d.Shares, ", ")}
		for i := range cols {
			cols[i] = q(cols[i])
		}
		b.WriteString(strings.Join(cols, ";") + "\r\n")
	}
	return []byte(b.String())
}
