package main

import (
	_ "embed"
	"strings"
	"sync"
)

//go:embed oui.tsv
var ouiData string

var (
	ouiOnce  sync.Once
	ouiTable map[string]string
)

// vendorFor looks up the manufacturer of a MAC address in the IEEE/Wireshark OUI list.
func vendorFor(mac string) string {
	ouiOnce.Do(func() {
		ouiTable = make(map[string]string, 60000)
		for _, line := range strings.Split(ouiData, "\n") {
			if i := strings.IndexByte(line, '\t'); i == 6 || i == 7 || i == 9 {
				ouiTable[line[:i]] = strings.TrimRight(line[i+1:], "\r")
			}
		}
	})
	hex := strings.ToUpper(strings.NewReplacer(":", "", "-", "").Replace(mac))
	if len(hex) != 12 {
		return ""
	}
	for _, n := range []int{9, 7, 6} {
		if v, ok := ouiTable[hex[:n]]; ok {
			return v
		}
	}
	return ""
}
