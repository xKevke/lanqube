import Foundation

enum PortCatalog {
    static let services: [UInt16: String] = [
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
    ]

    static let defaultPorts: [UInt16] = [
        21, 22, 23, 25, 53, 80, 81, 88, 110, 111, 135, 139, 143, 389, 443, 445, 515, 548, 554,
        631, 873, 993, 995, 1433, 1521, 1723, 1883, 2049, 3000, 3306, 3389, 5000, 5001, 5060,
        5432, 5900, 5985, 6379, 7000, 8000, 8008, 8009, 8080, 8081, 8123, 8443, 8888, 9000,
        9100, 9200, 10000, 27017, 32400, 62078,
    ]

    static let discoveryPorts: [UInt16] = [80, 443, 22, 445, 139, 135, 3389, 62078, 5000, 8080, 53, 9100]

    static let webPorts: Set<UInt16> = [80, 81, 3000, 5000, 8000, 8008, 8080, 8081, 8123, 8888, 9000, 9090, 10000, 32400]
    static let tlsWebPorts: Set<UInt16> = [443, 4443, 5001, 8443, 9443, 5986]
    static let bannerPorts: Set<UInt16> = [21, 22, 23, 25, 110, 143, 587, 3306, 5900, 5901]

    static func name(for port: UInt16) -> String { services[port] ?? "TCP \(port)" }

    /// Parses "22, 80-90, 443" into a sorted, de-duplicated list.
    static func parse(_ text: String) -> [UInt16] {
        var set = Set<UInt16>()
        for raw in text.split(whereSeparator: { ",; \n\t".contains($0) }) {
            let tok = raw.trimmingCharacters(in: .whitespaces)
            if tok.isEmpty { continue }
            let bits = tok.split(separator: "-").map { String($0) }
            if bits.count == 2, let a = UInt16(bits[0]), let b = UInt16(bits[1]), a > 0, a <= b {
                for p in a...b { set.insert(p) }
            } else if let p = UInt16(tok), p > 0 {
                set.insert(p)
            }
        }
        return set.sorted()
    }

    static func format(_ ports: [UInt16]) -> String {
        var parts: [String] = []
        var i = 0
        let s = ports.sorted()
        while i < s.count {
            var j = i
            while j + 1 < s.count && s[j + 1] == s[j] + 1 { j += 1 }
            parts.append(j - i >= 2 ? "\(s[i])-\(s[j])" : (i...j).map { String(s[$0]) }.joined(separator: ", "))
            i = j + 1
        }
        return parts.joined(separator: ", ")
    }
}
