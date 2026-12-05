# Upgrade auf V4 ohne PHP

Diese Anleitung behält den Projektordnernamen **`photo-software`** bei. Dadurch
bleiben die bereits gespeicherten Pfade korrekt und müssen nicht angepasst
werden.

> Den alten Projektordner erst löschen, wenn der Start und ein Testfoto
> erfolgreich waren.

## 1. Backup erstellen

Im **alten** Ordner `photo-software` ausführen:

```powershell
.\launcher\stop.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\backup_upgrade_v4_without_php.ps1"
```

Im Dialog eingeben:

1. `0` für **Backup**
2. `1` für einen Backup-Ordner neben dem Projektordner
3. als Namen zum Beispiel: `"photo-software_v4_backup"`
4. `j`, wenn auch Templates, aktive Vorlage, Events, Uploads und Fotos
   gesichert werden sollen
5. `j` zur Bestätigung

Der Backup-Ordner liegt danach neben `photo-software`, also zum Beispiel:

```text
C:\Users\AndreasRottmann\Desktop\photo-software_v4_backup
```

## 2. Alten Projektordner umbenennen

Im Explorer den bisherigen Ordner umbenennen:

```text
photo-software  →  photo-software_alt
```

## 3. Neuen Projektordner anlegen

Am gleichen Ort einen neuen, leeren Ordner mit dem ursprünglichen Namen
anlegen:

```text
photo-software
```

## 4. Neue V4-Dateien kopieren

Alle Dateien der neuen V4-Version in den neuen Ordner `photo-software`
kopieren.

Der neue Ordner muss anschließend auch diese Datei enthalten:

```text
backup_upgrade_v4_without_php.ps1
```

## 5. Alte Einstellungen wiederherstellen

Im **neuen** Ordner `photo-software` ausführen:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\backup_upgrade_v4_without_php.ps1"
```

Im Dialog eingeben:

1. `1` für **Wiederherstellen**
2. `1` für einen Ordner neben dem Projektordner
3. denselben Backup-Namen: `"photo-software_v4_backup"`
4. dieselbe Auswahl für Nutzdaten wie beim Backup (`j` oder `n`)
5. `j` zur Bestätigung

Das Skript kopiert die alten Einstellungen zurück und ersetzt dabei die
entsprechenden Konfigurationsdateien der neuen Version. Da der Projektordner
wieder `photo-software` heißt, bleiben die alten Pfade passend.

## 6. Watchdog-Port prüfen

Datei öffnen:

```text
booth\tools\python_portable\server_config.json
```

Prüfen, ob dieser Eintrag vorhanden ist. Falls nicht, direkt nach
`"Python_ServerPort": 8053,` einfügen:

```json
"WatchdogPort": 8054,
```

## 7. Caddy-Port-Datei prüfen

Prüfen, ob diese Datei vorhanden ist:

```text
launcher\caddy_port.json
```

Falls sie fehlt, neu anlegen mit diesem Inhalt:

```json
{ "CADDY_PORT": 8050 }
```

Wenn zuvor ein anderer Caddy-Port verwendet wurde, den eigenen Port statt
`8050` eintragen.

## 8. Nur bei geändertem Caddy-Port: Bridge-Freigabe prüfen

Nur wenn in Schritt 7 ein anderer Port als `8050` eingetragen wurde, diese
Datei öffnen:

```text
booth\tools\camerabridge\APIServer\ApiServer_settings.json
```

Im Eintrag `Bridge.AllowedOrigins` müssen beide Adressen mit dem verwendeten
Port vorhanden sein, zum Beispiel für Port `8060`:

```json
"AllowedOrigins": [ "http://127.0.0.1:8060", "http://localhost:8060" ]
```

## 9. Starten und testen

```powershell
.\launcher\start.ps1
```

Danach prüfen:

1. `http://localhost:8050/` öffnet die Photobox.
2. Kamera-Testaufnahme funktioniert.
3. Drucker-Test funktioniert.
4. Template-Editor lässt sich öffnen.

Erst wenn diese Punkte funktionieren, kann `photo-software_alt` gelöscht
werden.

## Weitere Konfigurationswerte

Für die Umstellung von PHP auf Python sind keine weiteren Werte in Kamera-,
Render-, Drucker-, General-, Worker- oder Browser-Konfigurationen manuell
hinzuzufügen. Diese Einstellungen werden in Schritt 5 unverändert aus dem
Backup übernommen.
