//go:build windows

package main

import (
	"context"
	"errors"
	"fmt"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// All DLLs are loaded from the Windows system directory only (no DLL search-order hijacking).
var (
	iphlpapi            = windows.NewLazySystemDLL("iphlpapi.dll")
	procIcmpCreateFile  = iphlpapi.NewProc("IcmpCreateFile")
	procIcmpCloseHandle = iphlpapi.NewProc("IcmpCloseHandle")
	procIcmpSendEcho    = iphlpapi.NewProc("IcmpSendEcho")
	procSendARP         = iphlpapi.NewProc("SendARP")
)

const osName = "windows"

// icmpEchoReply mirrors ICMP_ECHO_REPLY (64-bit layout, 40 bytes).
type icmpEchoReply struct {
	Address       uint32
	Status        uint32
	RoundTripTime uint32
	DataSize      uint16
	Reserved      uint16
	Data          uintptr
	TTL           uint8
	TOS           uint8
	Flags         uint8
	OptionsSize   uint8
	OptionsData   uintptr
}

// Compile-time check of the structure size on 64-bit Windows.
var _ [40]byte = [unsafe.Sizeof(icmpEchoReply{})]byte{}

// netOrder converts a host-order address to the in-memory form Windows expects (IPAddr).
func netOrder(ip uint32) uint32 {
	return ip>>24 | (ip>>8)&0xFF00 | (ip<<8)&0xFF0000 | ip<<24
}

// sysPing uses the ICMP helper API, which needs no administrator rights.
func sysPing(ctx context.Context, ip uint32, timeout time.Duration, attempts int) (float64, bool) {
	h, _, _ := procIcmpCreateFile.Call()
	if h == 0 || h == ^uintptr(0) {
		return 0, false
	}
	defer procIcmpCloseHandle.Call(h)

	payload := []byte("Lanqube-ping-v1!")
	reply := make([]byte, int(unsafe.Sizeof(icmpEchoReply{}))+len(payload)+16)
	dest := netOrder(ip)
	for i := 0; i < attempts && ctx.Err() == nil; i++ {
		start := time.Now()
		n, _, _ := procIcmpSendEcho.Call(h, uintptr(dest),
			uintptr(unsafe.Pointer(&payload[0])), uintptr(len(payload)), 0,
			uintptr(unsafe.Pointer(&reply[0])), uintptr(len(reply)), uintptr(timeout.Milliseconds()))
		if n == 0 {
			continue
		}
		r := (*icmpEchoReply)(unsafe.Pointer(&reply[0]))
		if r.Status == 0 && r.Address == dest {
			ms := float64(r.RoundTripTime)
			if ms < 1 {
				if ms = float64(time.Since(start).Microseconds()) / 1000; ms >= 1 {
					ms = 0.9
				}
			}
			return ms, true
		}
	}
	return 0, false
}

// sysARP asks Windows to resolve the MAC address of an on-link host.
func sysARP(ctx context.Context, ip, src uint32) string {
	var mac [8]byte
	size := uint32(6)
	r, _, _ := procSendARP.Call(uintptr(netOrder(ip)), uintptr(netOrder(src)),
		uintptr(unsafe.Pointer(&mac[0])), uintptr(unsafe.Pointer(&size)))
	if r != 0 || size != 6 {
		return ""
	}
	m := formatMAC(mac[:6])
	if m == "00:00:00:00:00:00" || m == "FF:FF:FF:FF:FF:FF" {
		return ""
	}
	return m
}

// sysGateways returns the IPv4 default gateway per interface index.
func sysGateways() map[int]uint32 {
	out := map[int]uint32{}
	size := uint32(16 * 1024)
	for try := 0; try < 3; try++ {
		buf := make([]byte, size)
		first := (*windows.IpAdapterAddresses)(unsafe.Pointer(&buf[0]))
		err := windows.GetAdaptersAddresses(windows.AF_INET, windows.GAA_FLAG_INCLUDE_GATEWAYS|windows.GAA_FLAG_SKIP_ANYCAST|windows.GAA_FLAG_SKIP_MULTICAST|windows.GAA_FLAG_SKIP_DNS_SERVER, 0, first, &size)
		if err == windows.ERROR_BUFFER_OVERFLOW {
			continue
		}
		if err != nil {
			return out
		}
		for aa := first; aa != nil; aa = aa.Next {
			for gw := aa.FirstGatewayAddress; gw != nil; gw = gw.Next {
				sa := gw.Address.Sockaddr
				if sa == nil || sa.Addr.Family != windows.AF_INET {
					continue
				}
				a := (*syscall.RawSockaddrInet4)(unsafe.Pointer(sa)).Addr
				v := uint32(a[0])<<24 | uint32(a[1])<<16 | uint32(a[2])<<8 | uint32(a[3])
				if v != 0 {
					out[int(aa.IfIndex)] = v
					break
				}
			}
		}
		return out
	}
	return out
}

func isConnRefused(err error) bool {
	return errors.Is(err, windows.WSAECONNREFUSED) || errors.Is(err, syscall.ECONNREFUSED)
}

// ---------- Opening devices in other programs ----------

func shellOpen(target string) error {
	t, err := windows.UTF16PtrFromString(target)
	if err != nil {
		return err
	}
	verb, _ := windows.UTF16PtrFromString("open")
	return windows.ShellExecute(0, verb, t, nil, nil, windows.SW_SHOWNORMAL)
}

func systemExe(name string) (string, error) {
	dir, err := windows.GetSystemDirectory()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, name), nil
}

// sysOpen starts the matching Windows program. `ip` is always a validated dotted quad and
// `share` a validated share name; programs are started by absolute path, never via a shell string.
func sysOpen(kind, ip string, port int, share string) error {
	switch kind {
	case "http", "https":
		return shellOpen(fmt.Sprintf("%s://%s:%d/", kind, ip, port))
	case "website":
		return shellOpen(websiteURL)
	case "vnc":
		return shellOpen("vnc://" + ip)
	case "ftp":
		return shellOpen("ftp://" + ip)
	case "smb":
		target := `\\` + ip
		if share != "" {
			target += `\` + share
		}
		return shellOpen(target)
	case "rdp":
		exe, err := systemExe("mstsc.exe")
		if err != nil {
			return err
		}
		return exec.Command(exe, "/v:"+ip).Start()
	case "ssh":
		cmdExe, err := systemExe("cmd.exe")
		if err != nil {
			return err
		}
		c := exec.Command(cmdExe, "/k", "ssh", ip)
		c.SysProcAttr = &syscall.SysProcAttr{CreationFlags: windows.CREATE_NEW_CONSOLE}
		return c.Start()
	}
	return errors.New("unbekannte Aktion")
}

func validShareName(s string) bool {
	return s != "" && len(s) <= 80 && !strings.ContainsAny(s, `\/:*?"<>|`) && !strings.Contains(s, "..") && s == cleanString(s, 80)
}
