# NiBu Photobooth Launcher

## Laufzeit

Der Launcher startet und überwacht vier lokale Komponenten:

- Caddy: Weboberfläche und Reverse Proxy
- Camera Bridge: Kamera-API
- Python-Hauptserver: Anwendungs-API
- Python-Rescue-Server (Watchdog): Neustart und Healthchecks

`start.bat` ruft `start.ps1` auf; `stop.bat` ruft `stop.ps1` auf. Der
Watchdog wird beim regulären Start mitgestartet und beim regulären Stopp über
seinen authentifizierten lokalen Endpunkt beendet.

## Konfiguration und Ports

- `caddy_port.json`: Caddy-Port (`CADDY_PORT`, Standard 8050)
- `booth/tools/camerabridge/APIServer/ApiServer_settings.json`: Bridge-Port
  (Standard 8052)
- `booth/tools/python_portable/server_config.json`: Python-Hauptserver,
  Rescue-Server und dessen Authentifizierung (Standards 8053 und 8054)

Bei einer Installation kopiert `install.bat` die Default-Konfigurationen,
entsperrt die Dateien und führt anschließend Firewall-, Task- und
Shortcut-Setup aus. Alle benötigten Laufzeitdateien werden vor dem Start
validiert.

## Healthchecks

- Caddy: `http://127.0.0.1:<Caddy-Port>/_health.txt`
- Camera Bridge: `http://127.0.0.1:<Bridge-Port>/api/status`
- Python-Hauptserver: `http://127.0.0.1:<Python-Port>/ping`
- Rescue-Server: `http://127.0.0.1:<Watchdog-Port>/ping`

Die API liefert Fehler als JSON mit `ok: false`, `error_key` und einer
verständlichen Meldung. Das erleichtert sowohl die Browser-Netzwerkkonsole
als auch die Anzeige im Frontend.

## Task Scheduler

`task_install.bat` legt den Watchdog-Task an. `task_start.bat` aktiviert und
startet ihn; `task_stop.bat` beendet und deaktiviert ihn. Ein manueller Stopp
des Backends sollte immer über `stop.bat` erfolgen, damit der Watchdog die
Dienste nicht erneut startet.
