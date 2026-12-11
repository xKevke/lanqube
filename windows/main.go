// Lanqube for Windows – network scanner.
//
// The window is a WebView2 control (via Wails); all scanning happens in Go.
// The same executable also works headless: see runCLI in mcp.go.
package main

import (
	"embed"
	"os"
	"path/filepath"

	"github.com/wailsapp/wails/v2"
	"github.com/wailsapp/wails/v2/pkg/options"
	"github.com/wailsapp/wails/v2/pkg/options/assetserver"
	"github.com/wailsapp/wails/v2/pkg/options/windows"
)

//go:embed all:frontend
var assets embed.FS

func main() {
	if runCLI(os.Args[1:]) {
		return
	}
	app := NewApp()

	// WebView2 keeps its cache here – inside the user's profile, never next to the program.
	dataDir, err := os.UserCacheDir()
	if err != nil {
		dataDir = os.TempDir()
	}

	err = wails.Run(&options.App{
		Title:            appName,
		Width:            1440,
		Height:           860,
		MinWidth:         980,
		MinHeight:        560,
		BackgroundColour: &options.RGBA{R: 243, G: 243, B: 243, A: 255},
		AssetServer:      &assetserver.Options{Assets: assets},
		OnStartup:        app.startup,
		OnShutdown:       app.shutdown,
		Bind:             []interface{}{app},
		SingleInstanceLock: &options.SingleInstanceLock{
			UniqueId: "de.wesolve-it.lanqube",
		},
		Windows: &windows.Options{
			WebviewUserDataPath: filepath.Join(dataDir, appName, "WebView2"),
			Theme:               windows.SystemDefault,
			Messages: &windows.Messages{
				InstallationRequired: "Lanqube benötigt die Microsoft WebView2-Laufzeit. Sie ist auf aktuellen Windows-Versionen bereits vorhanden.",
				UpdateRequired:       "Die Microsoft WebView2-Laufzeit muss aktualisiert werden.",
				MissingRequirements:  "Fehlende Voraussetzung",
				Webview2NotInstalled: "Die WebView2-Laufzeit ist nicht installiert.",
				Error:                "Fehler",
				FailedToInstall:      "Die Installation ist fehlgeschlagen.",
				DownloadPage:         "Die Download-Seite von Microsoft wird im Browser geöffnet. Bitte installiere die Laufzeit und starte Lanqube erneut.",
				PressOKToInstall:     "Mit OK wird die Laufzeit von Microsoft heruntergeladen und installiert.",
				ContactAdmin:         "Bitte wende dich an deinen Administrator.",
				InvalidFixedWebview2: "Die WebView2-Laufzeit ist ungültig.",
				WebView2ProcessCrash: "Die Anzeige wurde unerwartet beendet. Bitte starte Lanqube neu.",
			},
		},
	})
	if err != nil {
		os.Exit(1)
	}
}
