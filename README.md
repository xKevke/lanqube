# Lanqube

Netzwerkscanner für macOS und Windows. Zeigt alle Geräte im lokalen Netzwerk mit Namen,
Hersteller, MAC-Adresse, offenen Ports und Diensten. Ein Produkt von
[weSolve-IT](https://www.wesolve-it.de/).

- Erkennt beim Start automatisch das aktuelle Netzwerk und trägt den passenden Bereich ein;
  bei einem Netzwerkwechsel (WLAN, VPN, Dock) wird neu erkannt.
- Ping, ARP, TCP-Portscan, NetBIOS, mDNS/Bonjour, DNS, HTTP-/TLS-Titel, Banner
- Favoriten, eigene Namen, Verlauf, Export als CSV/JSON (beide Versionen lesen dasselbe JSON)
- Wake-on-LAN, Öffnen von Web, SSH, RDP, Freigaben
- MCP-Server für KI-Assistenten (siehe unten)

![Lanqube unter macOS](docs/screenshot-macos.jpg)

![Lanqube unter Windows](docs/screenshot-windows.jpg)

## Download

Fertige Programme gibt es unter [Releases](../../releases/latest):

- **macOS** (ab macOS 14, Apple Silicon und Intel): `Lanqube-x.y.z.dmg` öffnen und Lanqube
  in „Programme“ ziehen.
- **Windows** (10/11, 64 Bit): `Lanqube-x.y.z-windows.zip` entpacken und `Lanqube.exe` starten.

Die Downloads sind derzeit nicht signiert. macOS und Windows zeigen deshalb beim ersten Start
eine Warnung (macOS: Systemeinstellungen → Datenschutz & Sicherheit → „Dennoch öffnen“;
Windows: „Weitere Informationen“ → „Trotzdem ausführen“). Die Prüfsummen liegen jedem
Release bei.

## Aufbau

| Ordner | Inhalt |
| --- | --- |
| `Sources/Lanqube` | macOS-App (Swift, SwiftUI, ab macOS 14) |
| `Sources/CNetHelpers` | kleine C-Hilfen für ARP/Routing |
| `windows/` | Windows-App (Go + Wails v2, Oberfläche in `windows/frontend`) |
| `scripts/` | Build-Skripte |
| `docs/` | Bildschirmfotos |

## Bauen

```bash
./scripts/build_app.sh        # dist/Lanqube.app, dist/Lanqube-1.0.0.dmg (+ .sha256)
./scripts/build_windows.sh    # dist/Lanqube.exe, dist/Lanqube-1.0.0-windows.zip (+ .sha256)
```

Die Windows-Version wird auf dem Mac kreuzkompiliert (nur Go nötig, kein C-Compiler).
Icon, Versionsinfo und Manifest der exe stammen aus `windows/winres/`; nach Änderungen dort:

```bash
cd windows && go run github.com/tc-hib/go-winres@v0.3.3 make --arch amd64
```

Windows braucht die WebView2-Laufzeit. Sie ist in Windows 11 und aktuellem Windows 10
enthalten; fehlt sie, bietet Lanqube beim Start den Download von Microsoft an.

## Signieren

Für eine Weitergabe ohne Warnungen müssen beide Programme signiert werden.

**macOS** – Apple Developer Program (99 $/Jahr), Zertifikat „Developer ID Application“:

```bash
xcrun notarytool store-credentials lanqube --apple-id <Apple-ID> --team-id <TEAMID>
SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=lanqube ./scripts/build_app.sh
```

Das Skript signiert, lässt die DMG von Apple notarisieren und heftet das Ticket an.

**Windows** – Code-Signing-Zertifikat (z. B. Azure Trusted Signing oder ein OV/EV-Zertifikat):

```bash
signtool sign /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 /a Lanqube.exe
```

Danach meldet SmartScreen den Herausgeber „weSolve-IT“. Bei einem neuen Zertifikat kann
SmartScreen anfangs trotzdem warnen, bis genug Downloads vorliegen (EV-Zertifikate und
Trusted Signing sind sofort vertrauenswürdig). Fehlalarme einzelner Virenscanner lassen sich
beim Hersteller melden, bei Microsoft unter
<https://www.microsoft.com/wdsi/filesubmission>.

Die exe ist so gebaut, dass sie Scannern wenig Anlass gibt: kein Packer, keine eingebettete
oder nachgeladene DLL, keine Administratorrechte, kein Autostart, kein lauschender Port,
keine Internetverbindung außer dem Link zur Website, vollständige Versionsinformationen.

## KI-Anbindung (MCP)

Beide Programme sind zugleich ein MCP-Server (stdio). Werkzeuge: `list_networks`,
`scan_network`, `scan_host`, `wake_on_lan`.

Claude Code:

```bash
claude mcp add lanqube -- /Applications/Lanqube.app/Contents/MacOS/Lanqube --mcp
```

Claude Desktop (`claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "lanqube": {
      "command": "/Applications/Lanqube.app/Contents/MacOS/Lanqube",
      "args": ["--mcp"]
    }
  }
}
```

Unter Windows steht bei `command` der Pfad zur `Lanqube.exe`, z. B.
`C:\\Program Files\\Lanqube\\Lanqube.exe`. In der Mac-App zeigt
Einstellungen → „KI (MCP)“ den fertigen Eintrag zum Kopieren.

Schutz: höchstens 4096 Adressen pro Aufruf, öffentliche Adressen nur mit ausdrücklichem
`allow_public`, und alle Texte, die von Geräten im Netz stammen (Namen, Banner, Seitentitel),
werden bereinigt und als nicht vertrauenswürdig gekennzeichnet.

## Kommandozeile

```bash
Lanqube --version
Lanqube --scan 192.168.1.1-254 --ports 22,80,443 --out scan.json
Lanqube --mcp
```

## Sicherheit

- Öffentliche (nicht private) Adressen werden nur nach Rückfrage gescannt.
- Geöffnet werden nur Adressen mit erlaubtem Schema (http, https, ssh, smb, afp, vnc, rdp …),
  niemals Text, den ein Gerät geliefert hat.
- Importierte Dateien werden in der Größe begrenzt und bereinigt; CSV-Export entschärft Formeln.
- HTTP-/TLS-Abfragen folgen keinen Weiterleitungen und senden keine Cookies oder Anmeldedaten.
- Windows-Oberfläche: strikte Content-Security-Policy, kein `innerHTML`, keine externen Inhalte.
- Windows listet bewusst keine SMB-Freigaben auf: Das würde die Windows-Anmeldung des Nutzers
  an jedes gescannte Gerät schicken.
- Keine Telemetrie, keine Konten, keine Updates im Hintergrund.

Bitte nur Netzwerke scannen, für die eine Erlaubnis vorliegt.

## Stand

Die macOS-Version ist unter macOS getestet. Die Windows-Version ist neu und noch wenig getestet;
Fehlerberichte mit Windows-Version und Netzwerkadapter sind willkommen (bitte als Issue).

## Lizenz

[MIT](LICENSE). Die Windows-Version verwendet [Wails](https://wails.io) (MIT). Die
Herstellerliste (`oui.tsv`) beruht auf den öffentlichen MAC-Zuordnungen der IEEE.
