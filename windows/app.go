package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/wailsapp/wails/v2/pkg/runtime"
)

// App is the bridge between the window (frontend/) and the scanner.
//
// The frontend is treated as untrusted input: it never passes URLs, file paths or device
// objects. It names a view and an IP address, and App looks the device up itself.
type App struct {
	ctx   context.Context
	store *Store

	mu         sync.Mutex
	settings   Settings
	favorites  []Favorite
	names      nameStore
	history    []ScanRecord
	devices    map[uint32]Device
	engine     *Engine
	scanning   bool
	paused     bool
	done       int
	total      int
	scanStart  *JTime
	scanEnd    *JTime
	scanRange  string
	dirty      map[uint32]bool
	changed    bool
	rescanDone []string
	finished   bool
	netSig     string
}

func NewApp() *App {
	a := &App{store: newStore(), devices: map[uint32]Device{}, dirty: map[uint32]bool{}}
	a.settings = defaultSettings()
	a.store.readJSON("settings.json", &a.settings)
	a.settings.clean()
	a.store.readJSON("favorites.json", &a.favorites)
	favs := a.favorites[:0]
	for _, f := range a.favorites {
		if v, ok := parseIPv4(f.Device.IP); ok {
			sanitizeDevice(&f.Device, v)
			f.Key = f.Device.FavoriteKey()
			favs = append(favs, f)
		}
	}
	a.favorites = favs
	a.store.readJSON("names.json", &a.names)
	if a.names.Custom == nil {
		a.names.Custom = map[string]string{}
	}
	if a.names.Known == nil {
		a.names.Known = map[string]string{}
	}
	a.history = a.store.loadHistory()
	return a
}

func (a *App) startup(ctx context.Context) {
	a.ctx = ctx
	go a.pump()
}

func (a *App) shutdown(ctx context.Context) {
	a.mu.Lock()
	e := a.engine
	a.mu.Unlock()
	if e != nil {
		e.Cancel()
	}
}

// pump sends coalesced updates to the window a few times per second and watches for
// network changes (new Wi-Fi, cable plugged in, VPN …).
func (a *App) pump() {
	tick := time.NewTicker(250 * time.Millisecond)
	defer tick.Stop()
	n := 0
	for {
		select {
		case <-a.ctx.Done():
			return
		case <-tick.C:
		}
		a.mu.Lock()
		var batch *ScanBatch
		if a.changed {
			b := a.batchLocked()
			batch = &b
		}
		a.mu.Unlock()
		if batch != nil {
			runtime.EventsEmit(a.ctx, "scan", *batch)
		}
		if n++; n%12 == 0 {
			info := a.Network()
			a.mu.Lock()
			changed := a.netSig != "" && a.netSig != info.signature()
			a.netSig = info.signature()
			a.mu.Unlock()
			if changed {
				runtime.EventsEmit(a.ctx, "network", info)
			}
		}
	}
}

// ---------- View models ----------

type InterfaceInfo struct {
	Name    string `json:"name"`
	Address string `json:"address"`
	CIDR    string `json:"cidr"`
	Range   string `json:"range"`
}

type NetInfo struct {
	Interfaces []InterfaceInfo `json:"interfaces"`
	Current    *InterfaceInfo  `json:"current"`
	Gateway    string          `json:"gateway"`
	Hostname   string          `json:"hostname"`
}

func (n NetInfo) signature() string {
	if n.Current == nil {
		return "-"
	}
	return n.Current.CIDR + "|" + n.Current.Address + "|" + n.Gateway
}

type HistoryItem struct {
	ID        string `json:"id"`
	StartedAt JTime  `json:"startedAt"`
	Range     string `json:"range"`
	Devices   int    `json:"devices"`
	OpenPorts int    `json:"openPorts"`
}

type ScanState struct {
	Scanning   bool   `json:"scanning"`
	Paused     bool   `json:"paused"`
	Done       int    `json:"done"`
	Total      int    `json:"total"`
	StartedAt  *JTime `json:"startedAt"`
	FinishedAt *JTime `json:"finishedAt"`
	Range      string `json:"range"`
}

type ScanBatch struct {
	State      ScanState     `json:"state"`
	Devices    []Device      `json:"devices"`
	Finished   bool          `json:"finished"`
	History    []HistoryItem `json:"history"`
	RescanDone []string      `json:"rescanDone"`
}

type InitData struct {
	Version   string            `json:"version"`
	OS        string            `json:"os"`
	Network   NetInfo           `json:"network"`
	Settings  Settings          `json:"settings"`
	Presets   map[string]string `json:"presets"`
	Favorites []string          `json:"favorites"`
	History   []HistoryItem     `json:"history"`
	State     ScanState         `json:"state"`
	Devices   []Device          `json:"devices"`
	MCPConfig string            `json:"mcpConfig"`
}

type ViewData struct {
	Devices []Device     `json:"devices"`
	Record  *HistoryItem `json:"record"`
}

func (a *App) historyItemsLocked() []HistoryItem {
	out := make([]HistoryItem, 0, len(a.history))
	for _, r := range a.history {
		out = append(out, HistoryItem{ID: r.ID, StartedAt: r.StartedAt, Range: r.Range, Devices: len(r.Devices), OpenPorts: r.Stats.OpenPorts})
	}
	return out
}

func (a *App) stateLocked() ScanState {
	return ScanState{Scanning: a.scanning, Paused: a.paused, Done: a.done, Total: a.total, StartedAt: a.scanStart, FinishedAt: a.scanEnd, Range: a.scanRange}
}

func (a *App) favoriteKeysLocked() []string {
	keys := make([]string, 0, len(a.favorites))
	for _, f := range a.favorites {
		keys = append(keys, f.Key)
	}
	return keys
}

// annotateLocked adds the user's own name and the name remembered from earlier scans.
func (a *App) annotateLocked(d *Device) {
	d.CustomName = a.names.Custom[d.FavoriteKey()]
	d.RememberedName = ""
	if d.DiscoveredName() == "" && d.MAC != "" && !d.RandomizedMAC {
		d.RememberedName = a.names.Known[d.MAC]
	}
	d.normalize()
}

func (a *App) batchLocked() ScanBatch {
	b := ScanBatch{State: a.stateLocked(), Devices: make([]Device, 0, len(a.dirty)), Finished: a.finished, RescanDone: a.rescanDone}
	for ip := range a.dirty {
		if d, ok := a.devices[ip]; ok {
			a.annotateLocked(&d)
			b.Devices = append(b.Devices, d)
		}
	}
	if a.finished {
		b.History = a.historyItemsLocked()
	}
	if b.RescanDone == nil {
		b.RescanDone = []string{}
	}
	a.dirty, a.changed, a.finished, a.rescanDone = map[uint32]bool{}, false, false, nil
	return b
}

func sortedDevices(m map[uint32]Device) []Device {
	list := make([]Device, 0, len(m))
	for _, d := range m {
		list = append(list, d)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].IPValue < list[j].IPValue })
	return list
}

// viewLocked returns the devices of a view: "current", "favorites" or a history ID.
func (a *App) viewLocked(view string) ([]Device, *ScanRecord) {
	switch view {
	case "current":
		return sortedDevices(a.devices), nil
	case "favorites":
		list := make([]Device, 0, len(a.favorites))
		for _, f := range a.favorites {
			d := f.Device
			d.Alive = false
			for _, live := range a.devices {
				if live.FavoriteKey() == f.Key {
					d = live
					break
				}
			}
			list = append(list, d)
		}
		return list, nil
	}
	for i := range a.history {
		if a.history[i].ID == view {
			return append([]Device(nil), a.history[i].Devices...), &a.history[i]
		}
	}
	return []Device{}, nil
}

func (a *App) findLocked(view, ip string) (Device, bool) {
	v, ok := parseIPv4(ip)
	if !ok {
		return Device{}, false
	}
	list, _ := a.viewLocked(view)
	for _, d := range list {
		if d.IPValue == v {
			a.annotateLocked(&d)
			return d, true
		}
	}
	return Device{}, false
}

// ---------- Methods called by the window ----------

func (a *App) Init() InitData {
	net := a.Network()
	a.mu.Lock()
	defer a.mu.Unlock()
	a.netSig = net.signature()
	devs, _ := a.viewLocked("current")
	for i := range devs {
		a.annotateLocked(&devs[i])
	}
	return InitData{
		Version: appVersion, OS: osName, Network: net, Settings: a.settings,
		Presets: map[string]string{
			"standard": formatPorts(defaultPorts), "web": formatPorts(webOnlyPorts), "wellKnown": "1-1024",
		},
		Favorites: a.favoriteKeysLocked(), History: a.historyItemsLocked(), State: a.stateLocked(), Devices: devs,
		MCPConfig: mcpConfigText(),
	}
}

func mcpConfigText() string {
	exe, err := os.Executable()
	if err != nil {
		exe = "Lanqube.exe"
	}
	cfg := obj{"mcpServers": obj{"lanqube": obj{"command": exe, "args": []string{"--mcp"}}}}
	b, _ := json.MarshalIndent(cfg, "", "  ")
	return string(b)
}

// Network reports the network this computer is in right now.
func (a *App) Network() NetInfo {
	list := localInterfaces()
	cur, gw := currentNetwork(list)
	host, _ := os.Hostname()
	info := NetInfo{Interfaces: []InterfaceInfo{}, Hostname: cleanString(host, 120)}
	conv := func(i LocalInterface) InterfaceInfo {
		return InterfaceInfo{Name: i.Name, Address: ipString(i.Address), CIDR: i.CIDR(), Range: i.SuggestedRange()}
	}
	for _, i := range list {
		if i.Prefix() >= 8 {
			info.Interfaces = append(info.Interfaces, conv(i))
		}
	}
	if cur != nil {
		c := conv(*cur)
		info.Current = &c
		if gw != 0 {
			info.Gateway = ipString(gw)
		}
	}
	return info
}

type StartResult struct {
	Error       string `json:"error"`
	NeedConfirm bool   `json:"needConfirm"`
	Total       int    `json:"total"`
}

func (a *App) StartScan(rangeText string, confirmedPublic bool) StartResult {
	rangeText = cleanString(rangeText, 400)
	addrs, err := parseRange(rangeText)
	if err != nil {
		return StartResult{Error: err.Error()}
	}
	// Scanning other people's systems without permission can be illegal – ask first.
	if !confirmedPublic {
		for _, ip := range addrs {
			if !isPrivateIP(ip) {
				return StartResult{NeedConfirm: true}
			}
		}
	}
	a.mu.Lock()
	if a.scanning {
		a.mu.Unlock()
		return StartResult{Error: "Es läuft bereits ein Scan."}
	}
	e := newEngine(rangeText, addrs, a.settings.options())
	a.engine, a.scanning, a.paused = e, true, false
	a.devices, a.dirty = map[uint32]Device{}, map[uint32]bool{}
	a.done, a.total, a.scanStart, a.scanEnd, a.scanRange = 0, len(addrs), now(), nil, rangeText
	a.changed = true
	a.mu.Unlock()

	e.onDevice = func(d Device) {
		a.mu.Lock()
		if a.engine == e {
			a.learnLocked(d)
			a.devices[d.IPValue] = d
			a.dirty[d.IPValue], a.changed = true, true
		}
		a.mu.Unlock()
	}
	e.onProgress = func(done, total int) {
		a.mu.Lock()
		if a.engine == e {
			a.done, a.changed = done, true
		}
		a.mu.Unlock()
	}
	go func() {
		rec := e.Run()
		a.mu.Lock()
		defer a.mu.Unlock()
		if a.engine != e {
			return
		}
		a.engine, a.scanning, a.paused, a.scanEnd = nil, false, false, now()
		a.finished, a.changed = true, true
		a.history = append([]ScanRecord{rec}, a.history...)
		a.store.saveRecord(rec)
		for len(a.history) > 30 {
			a.store.deleteRecord(a.history[len(a.history)-1].ID)
			a.history = a.history[:len(a.history)-1]
		}
		favChanged := false
		for i := range a.favorites {
			for _, d := range rec.Devices {
				if d.FavoriteKey() == a.favorites[i].Key {
					a.favorites[i].Device, favChanged = d, true
				}
			}
		}
		if favChanged {
			a.store.writeJSON("favorites.json", a.favorites)
		}
		a.store.writeJSON("names.json", a.names)
	}()
	return StartResult{Total: len(addrs)}
}

func (a *App) learnLocked(d Device) {
	if n := d.DiscoveredName(); n != "" && d.MAC != "" && !d.RandomizedMAC {
		a.names.Known[d.MAC] = n
	}
}

func (a *App) StopScan() {
	a.mu.Lock()
	e := a.engine
	a.mu.Unlock()
	if e != nil {
		e.Cancel()
	}
}

func (a *App) TogglePause() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.engine == nil {
		return false
	}
	a.paused = !a.paused
	a.engine.SetPaused(a.paused)
	a.changed = true
	return a.paused
}

// Rescan probes one device again and merges the result into the current list.
func (a *App) Rescan(ip string) string {
	v, ok := parseIPv4(ip)
	if !ok {
		return "Ungültige Adresse"
	}
	a.mu.Lock()
	if a.scanning {
		a.mu.Unlock()
		return "Während eines Scans nicht möglich"
	}
	opt := a.settings.options()
	a.mu.Unlock()
	go func() {
		e := newEngine(ipString(v), []uint32{v}, opt)
		rec := e.Run()
		a.mu.Lock()
		defer a.mu.Unlock()
		if len(rec.Devices) == 1 {
			a.learnLocked(rec.Devices[0])
			a.devices[v] = rec.Devices[0]
		} else if old, ok := a.devices[v]; ok {
			old.Alive = false
			a.devices[v] = old
		}
		a.dirty[v], a.changed = true, true
		a.rescanDone = append(a.rescanDone, ipString(v))
	}()
	return ""
}

func (a *App) View(view string) ViewData {
	a.mu.Lock()
	defer a.mu.Unlock()
	devs, rec := a.viewLocked(view)
	for i := range devs {
		a.annotateLocked(&devs[i])
	}
	out := ViewData{Devices: devs}
	if rec != nil {
		out.Record = &HistoryItem{ID: rec.ID, StartedAt: rec.StartedAt, Range: rec.Range, Devices: len(rec.Devices), OpenPorts: rec.Stats.OpenPorts}
	}
	return out
}

func (a *App) DeleteHistory(id string) []HistoryItem {
	a.mu.Lock()
	defer a.mu.Unlock()
	for i := range a.history {
		if a.history[i].ID == id {
			a.store.deleteRecord(a.history[i].ID)
			a.history = append(a.history[:i], a.history[i+1:]...)
			break
		}
	}
	return a.historyItemsLocked()
}

func (a *App) ToggleFavorite(view, ip string) []string {
	a.mu.Lock()
	defer a.mu.Unlock()
	d, ok := a.findLocked(view, ip)
	if !ok {
		return a.favoriteKeysLocked()
	}
	key := d.FavoriteKey()
	removed := false
	for i := range a.favorites {
		if a.favorites[i].Key == key {
			a.favorites = append(a.favorites[:i], a.favorites[i+1:]...)
			removed = true
			break
		}
	}
	if !removed {
		a.favorites = append(a.favorites, Favorite{Key: key, Device: d})
	}
	a.store.writeJSON("favorites.json", a.favorites)
	return a.favoriteKeysLocked()
}

// Rename binds a user-chosen name to the device's MAC address (or its IP).
func (a *App) Rename(view, ip, name string) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	d, ok := a.findLocked(view, ip)
	if !ok {
		return false
	}
	if name = cleanString(name, 80); name == "" {
		delete(a.names.Custom, d.FavoriteKey())
	} else {
		a.names.Custom[d.FavoriteKey()] = name
	}
	a.store.writeJSON("names.json", a.names)
	return true
}

// Action opens a device in the matching program. Only fixed actions exist; the target is
// always built here from the validated IP address and a port the device actually has open.
func (a *App) Action(view, ip, kind string, arg int) string {
	a.mu.Lock()
	d, ok := a.findLocked(view, ip)
	a.mu.Unlock()
	if !ok {
		return "Gerät nicht gefunden"
	}
	var err error
	switch kind {
	case "web":
		if arg < 1 || arg > 65535 || !d.hasPort(uint16(arg)) {
			return "Port ist nicht offen"
		}
		scheme := "http"
		if tlsWebPorts[uint16(arg)] {
			scheme = "https"
		}
		err = sysOpen(scheme, d.IP, arg, "")
	case "smb", "rdp", "ssh", "vnc", "ftp":
		err = sysOpen(kind, d.IP, 0, "")
	case "share":
		if arg < 0 || arg >= len(d.Shares) || !validShareName(d.Shares[arg]) {
			return "Freigabe kann nicht geöffnet werden"
		}
		err = sysOpen("smb", d.IP, 0, d.Shares[arg])
	default:
		return "Unbekannte Aktion"
	}
	if err != nil {
		return "Konnte nicht geöffnet werden"
	}
	return ""
}

func (a *App) OpenWebsite() { sysOpen("website", "", 0, "") }

func (a *App) Wake(view, ip string) string {
	a.mu.Lock()
	d, ok := a.findLocked(view, ip)
	a.mu.Unlock()
	if !ok || d.MAC == "" {
		return "Keine MAC-Adresse bekannt"
	}
	sent := false
	for _, i := range localInterfaces() {
		if i.Prefix() >= 8 && i.Prefix() <= 30 && i.contains(d.IPValue) {
			sent = wakeOnLAN(d.MAC, i.Broadcast())
		}
	}
	if !sent {
		sent = wakeOnLAN(d.MAC, 0xFFFFFFFF)
	}
	if !sent {
		return "Wake-on-LAN fehlgeschlagen"
	}
	return "Wake-on-LAN an " + d.MAC + " gesendet"
}

func (a *App) Copy(text string) {
	if len(text) > 1<<20 {
		return
	}
	runtime.ClipboardSetText(a.ctx, text)
}

// Export asks where to save and writes the given view as JSON or CSV.
func (a *App) Export(view, format string, ips []string) string {
	a.mu.Lock()
	devs, hist := a.viewLocked(view)
	for i := range devs {
		a.annotateLocked(&devs[i])
	}
	rec := ScanRecord{ID: newUUID(), App: appName, FormatVersion: 1, Range: a.scanRange, StartedAt: JTime{time.Now()}, FinishedAt: a.scanEnd}
	if a.scanStart != nil {
		rec.StartedAt = *a.scanStart
	}
	if hist != nil {
		rec = *hist
	}
	a.mu.Unlock()
	if len(ips) > 0 {
		want := map[string]bool{}
		for _, ip := range ips {
			want[ip] = true
		}
		sel := devs[:0]
		for _, d := range devs {
			if want[d.IP] {
				sel = append(sel, d)
			}
		}
		devs = sel
	}
	if len(devs) == 0 {
		return "Keine Scan-Daten zum Exportieren"
	}
	rec.Devices = devs
	rec.Stats.Alive, rec.Stats.OpenPorts = len(devs), 0
	for _, d := range devs {
		rec.Stats.OpenPorts += len(d.Ports)
	}
	if rec.Host == "" {
		h, _ := os.Hostname()
		rec.Host = cleanString(h, 120)
	}

	ext, filter := "json", runtime.FileFilter{DisplayName: "JSON (*.json)", Pattern: "*.json"}
	if format == "csv" {
		ext, filter = "csv", runtime.FileFilter{DisplayName: "CSV für Excel (*.csv)", Pattern: "*.csv"}
	}
	path, err := runtime.SaveFileDialog(a.ctx, runtime.SaveDialogOptions{
		Title:           "Scan exportieren",
		DefaultFilename: fmt.Sprintf("Lanqube-Scan_%s.%s", rec.StartedAt.Local().Format("2006-01-02_15-04"), ext),
		Filters:         []runtime.FileFilter{filter},
	})
	if err != nil || path == "" {
		return ""
	}
	if !strings.HasSuffix(strings.ToLower(path), "."+ext) {
		path += "." + ext
	}
	var data []byte
	if format == "csv" {
		data = exportCSV(rec)
	} else if data, err = exportJSON(rec); err != nil {
		return "Export fehlgeschlagen"
	}
	if err := os.WriteFile(path, data, 0o600); err != nil {
		return "Datei konnte nicht geschrieben werden"
	}
	return "Exportiert"
}

type ImportResult struct {
	ID      string        `json:"id"`
	Error   string        `json:"error"`
	History []HistoryItem `json:"history"`
}

// Import reads a scan exported by Lanqube (Windows or macOS) into the history.
func (a *App) Import() ImportResult {
	path, err := runtime.OpenFileDialog(a.ctx, runtime.OpenDialogOptions{
		Title:   "Scan importieren",
		Filters: []runtime.FileFilter{{DisplayName: "JSON (*.json)", Pattern: "*.json"}},
	})
	if err != nil || path == "" {
		return ImportResult{}
	}
	rec, err := readRecord(path)
	if err != nil {
		return ImportResult{Error: "Datei konnte nicht gelesen werden: " + err.Error()}
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	for _, h := range a.history {
		if h.ID == rec.ID {
			rec.ID = newUUID()
		}
	}
	a.history = append([]ScanRecord{rec}, a.history...)
	sort.SliceStable(a.history, func(i, j int) bool { return a.history[i].StartedAt.After(a.history[j].StartedAt.Time) })
	a.store.saveRecord(rec)
	return ImportResult{ID: rec.ID, History: a.historyItemsLocked()}
}

func (a *App) SaveSettings(s Settings) Settings {
	s.clean()
	a.mu.Lock()
	defer a.mu.Unlock()
	a.settings = s
	a.store.writeJSON("settings.json", s)
	return s
}

// CountPorts tells the settings dialog how many ports a custom list contains.
func (a *App) CountPorts(text string) int {
	if len(text) > 4000 {
		return 0
	}
	return len(parsePorts(text))
}
