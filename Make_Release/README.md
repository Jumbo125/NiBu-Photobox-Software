# NiBu-Installationspaket erstellen (PHP-freie Version)

Fuer ein neues Windows-System genuegt ein Doppelklick auf `Release-bauen.cmd`
in diesem Ordner. Windows fragt dabei einmal nach der Administratorfreigabe,
damit alle geschuetzten Python-Abhaengigkeiten zuverlaessig gelesen werden
koennen. Das Fenster fragt nach der Versionsnummer. Bei Eingabe von `2_10`
entsteht zum Beispiel:

`Make_Release/Release/2_10/NiBu_Photobox_win64_v2_10_30_11_2026.zip`

Daneben wird eine Datei mit der SHA256-Pruefsumme angelegt. Alle erzeugten
Dateien liegen nach Version getrennt unter `Make_Release/Release/<Version>/`
und werden nicht in Git eingecheckt.

Alternativ im Terminal:

```powershell
Set-Location .\Make_Release
.\Release-bauen.ps1 -Version 2_10
```

Mit `-DryRun` wird nur geprueft, welche Dateien gepackt wuerden. Dabei wird
kein ZIP erzeugt:

```powershell
.\Release-bauen.ps1 -Version 2_10 -DryRun
```

## Zentrale Paketliste

Alle Paketregeln stehen in [release-package.json](release-package.json).
Es wird alles aufgenommen, ausser den dort ausgeschlossenen Ordnern und
Dateien. Die Datei definiert auch die Pflichtdateien, die erzeugten
Standardkonfigurationen und die Standardports.

Der Windows-Builder schliesst die Linux-Builddaten konsequent aus: den
Ordner `Make_Release_linux`, Linux-Runtimes unter `booth/tools`, die
Linux-Varianten von Launcher und Browser sowie die Caddy-Binaries `caddy_amd`
und `caddy_arm`. Fuer Windows wird dabei ausschliesslich die Laufzeit unter
`booth/tools/python_portable/python_windows` verwendet; deren Inhalte landen
im Paket direkt unter `booth/tools/python_portable`. Die Liste
`forbiddenPackagePaths` sichert diese Trennung zusaetzlich ab: Falls ein
solcher Pfad trotz einer geaenderten Ausschlussregel
ausgewaehlt wuerde, bricht der Build vor dem Erstellen des ZIPs ab.

Die Release-Konfiguration dieses Branches verwendet ausschliesslich Caddy,
Camera-Bridge, den Python-Hauptserver und den Python-Watchdog:

- Caddy: `8050`
- Camera-Bridge: `8052`
- Python-Hauptserver: `8053`
- Python-Watchdog: `8054`

Der Windows-Task erscheint im Aufgabenplaner als
`NiBu Photobooth Watchdog - V4_without_php`. In der Aufgabenbeschreibung steht
zusätzlich, dass es sich um die PHP-freie V4-Version handelt.

Beim Packen werden `launcher/caddy_port.json`,
`launcher/defaultConfig/server_config.json`,
`launcher/defaultConfig/ApiServer_settings.json` und
`launcher/watchdog_taskname.txt` frisch aus ihren Templates erzeugt. Das ZIP
enthaelt deshalb keine lokale Port- oder Pfadkonfiguration, aber den fuer die
Taskplaner-Pruefung benoetigten Standard-Tasknamen.

## Enthalten und bewusst ausgeschlossen

Enthalten sind unter anderem `booth`, `launcher`, `browser`, `Caddy`,
`NiBuLauncher.exe`, CameraBridge, die portable Python-Umgebung, der
Python-Web-API-Code, `watchdog_server.py`, Signaturzertifikat, Dimmer und –
falls vorhanden – `autologWin`.

Bewusst nicht enthalten sind Git-/Entwicklungsdaten, lokale Konfigurationen,
Events, Aufnahmen, persoenliche Templates, Logs, Cache-Ordner,
Backups sowie die alte PHP-Laufzeit und alle PHP-Dateien. Die vier
versionierten Standard-Hintergrundbilder unter `booth/uploads` sind die
gezielte Ausnahme, damit die voreingestellte Hintergrundgrafik sofort
verfuegbar ist. Das Paket ist damit
eine saubere Neuinstallation der PHP-freien Version und kein Backup eines
laufenden PCs.

Nach dem Entpacken auf dem Ziel-PC zuerst
`Install_NiBu_CodeSigning_Cert.cmd` als Administrator ausfuehren. Danach
`NiBuLauncher.exe` als Administrator starten und dort **Vollinstallation**
waehlen.
