# NiBu-Installationspaket erstellen

Für ein neues Windows-System genügt ein Doppelklick auf `Release-bauen.cmd` im Hauptordner. Windows fragt dabei einmal nach der Administratorfreigabe, damit alle geschützten Python-Abhängigkeiten zuverlässig gelesen werden können.
Das Fenster fragt nach der Versionsnummer. Bei Eingabe von `2_09` entsteht zum Beispiel:

`NiBu_Photobox_win64_v2_09_30_11_2026.zip`

Daneben wird eine Datei mit der SHA256-Prüfsumme angelegt. Standardmäßig liegen beide Dateien auf dem Desktop.

Alternativ im Terminal:

```powershell
.\Release-bauen.ps1 -Version 2_09
```

Mit `-DryRun` wird nur geprüft, welche Dateien gepackt würden. Dabei wird kein ZIP erzeugt.

## Zentrale Paketliste

Alle Paketregeln stehen in [launcher/release-package.json](launcher/release-package.json). Die Regel ist bewusst einfach: **Alles wird aufgenommen, außer den dort ausgeschlossenen Ordnern und Dateien.** Ein neuer benötigter Hauptordner wird daher automatisch in das nächste Release übernommen. Nicht benötigte Entwicklungs- oder PC-Daten können unter `excludeDirs`, `excludeFiles` oder `excludeFilePatterns` ergänzt werden.

Die Datei enthält außerdem:

- `requiredSourcePaths`: Der Builder bricht ab, wenn eine für die Neuinstallation nötige Originaldatei fehlt.
- `requiredPackagePaths`: Prüfung des vorbereiteten ZIP-Inhalts.
- `generatedFiles`: Erzeugt beim Packen die frischen Standard-Konfigurationen für Caddy, Bridge und Python aus den Templates. Dadurch enthält das ZIP keine lokale Konfiguration dieses PCs.
- `defaultPorts`: Die Standardports. Sie werden beim Packen automatisch in die erzeugten Konfigurationsdateien eingesetzt; zum Ändern genügt diese eine Stelle.

## Enthalten und bewusst ausgeschlossen

Enthalten sind unter anderem `booth`, `launcher`, `browser`, `php`, `Caddy`, `NiBuLauncher.exe`, CameraBridge, Python portable, Signaturzertifikat, Dimmer und – falls vorhanden – `autologWin`.

Bewusst nicht enthalten sind Git-/Entwicklungsdaten, `Debug`, `dumps`, `screenshots`, Logs, Cache-Ordner, lokale Konfigurationen, Events, Aufnahmen, Uploads und persönliche Templates. Das Paket ist damit eine saubere Neuinstallation und kein Backup eines laufenden PCs.

Nach dem Entpacken auf dem Ziel-PC zuerst `Install_NiBu_CodeSigning_Cert.cmd` als Administrator ausführen. Danach `NiBuLauncher.exe` als Administrator starten und dort **Vollinstallation** wählen.
