# NiBu Photobooth Launcher für Linux

Dieser Ordner enthält die Linux-Helferskripte des Launchers. Gestartet wird
aus dem Photobox-Hauptordner mit:

```bash
./start_launcher.sh
```

Die wichtigsten Skripte sind `install.sh`, `backend-control.sh`,
`edit_ports.sh`, die `task_*.sh`-Watchdog-Skripte und die
`firewall_*.sh`-Skripte. Sie verwenden den Photobox-Hauptordner und starten
Caddy, die Camera Bridge sowie die portable Python-Laufzeit unter `booth/`.

Windows-spezifische Batch-, PowerShell- und Task-Scheduler-Skripte gehören
nicht zu diesem Linux-Release.
