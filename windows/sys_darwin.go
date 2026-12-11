//go:build darwin

// Development build only: lets the Windows edition be run and tested on a Mac.
// The shipped macOS app is the native Swift version.
package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"syscall"
	"time"

	"github.com/wailsapp/wails/v2/pkg/runtime"
)

// DevReport exists only in the macOS development build: the window reports its state so an
// automated test can check that the page, its security policy and the bindings work together.
func (a *App) DevReport(s string) {
	fmt.Fprintln(os.Stderr, "DEVREPORT", s)
	if os.Getenv("LANQUBE_SELFTEST") != "" {
		go func() { time.Sleep(300 * time.Millisecond); runtime.Quit(a.ctx) }()
	}
}

const osName = "darwin"

func sysPing(ctx context.Context, ip uint32, timeout time.Duration, attempts int) (float64, bool) {
	c, cancel := context.WithTimeout(ctx, timeout*time.Duration(attempts)+time.Second)
	defer cancel()
	start := time.Now()
	out, err := exec.CommandContext(c, "/sbin/ping", "-c", "1", "-W", fmt.Sprint(timeout.Milliseconds()), ipString(ip)).Output()
	if err != nil {
		return 0, false
	}
	if m := regexp.MustCompile(`time=([0-9.]+)`).FindSubmatch(out); m != nil {
		var ms float64
		fmt.Sscan(string(m[1]), &ms)
		return ms, true
	}
	return float64(time.Since(start).Microseconds()) / 1000, true
}

func sysARP(ctx context.Context, ip, src uint32) string {
	select {
	case <-time.After(1500 * time.Millisecond):
	case <-ctx.Done():
		return ""
	}
	out, _ := exec.CommandContext(ctx, "/usr/sbin/arp", "-n", ipString(ip)).Output()
	m := regexp.MustCompile(`at ([0-9a-fA-F:]+) on`).FindSubmatch(out)
	if m == nil {
		return ""
	}
	parts := strings.Split(string(m[1]), ":")
	for i, p := range parts {
		if len(p) == 1 {
			parts[i] = "0" + p
		}
	}
	return normalizeMAC(strings.Join(parts, ":"))
}

func sysGateways() map[int]uint32 {
	out := map[int]uint32{}
	b, err := exec.Command("/sbin/route", "-n", "get", "default").Output()
	if err != nil {
		return out
	}
	var gw uint32
	var name string
	for _, l := range strings.Split(string(b), "\n") {
		l = strings.TrimSpace(l)
		if strings.HasPrefix(l, "gateway:") {
			gw, _ = parseIPv4(strings.TrimPrefix(l, "gateway:"))
		}
		if strings.HasPrefix(l, "interface:") {
			name = strings.TrimSpace(strings.TrimPrefix(l, "interface:"))
		}
	}
	if ifi, err := net.InterfaceByName(name); err == nil && gw != 0 {
		out[ifi.Index] = gw
	}
	return out
}

func isConnRefused(err error) bool { return errors.Is(err, syscall.ECONNREFUSED) }

func sysOpen(kind, ip string, port int, share string) error {
	var url string
	switch kind {
	case "http", "https":
		url = fmt.Sprintf("%s://%s:%d/", kind, ip, port)
	case "website":
		url = websiteURL
	case "vnc", "ftp", "ssh", "rdp":
		url = kind + "://" + ip
	case "smb":
		url = "smb://" + ip
	default:
		return errors.New("unbekannte Aktion")
	}
	return exec.Command("/usr/bin/open", url).Start()
}

func validShareName(s string) bool {
	return s != "" && len(s) <= 80 && !strings.ContainsAny(s, `\/:*?"<>|`) && !strings.Contains(s, "..")
}
