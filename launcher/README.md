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

## Launcher-Installation unter WSL

WSL hat keinen vollständigen Desktop. Zwei Funktionen des Launchers brauchen
Programme, die dort fehlen. Auf einem Linux-Desktop (Mint, Ubuntu, Raspberry
Pi OS mit Desktop) treten die Probleme normalerweise nicht auf.

### Start

Den Launcher als normalen Benutzer starten, **nicht** mit `sudo`:

```bash
./start_launcher.sh
```

Mit `sudo` läuft er als root. Dann zeigen Autostart-Pfad und Benutzerdienste
auf `/root`, und `XDG_RUNTIME_DIR` fehlt.

Den Photobox-Ordner am besten im Linux-Dateisystem ablegen, etwa unter `~/`,
und nicht unter `/mnt/c/...`. Auf dem Windows-Laufwerk ist nach dem Kopieren
oder Verschieben der Programmdatei einmal ein Absturz beim Start
aufgetreten (`Segmentation fault`). Dieselbe Datei lief nach dem erneuten
Anlegen fehlerfrei. Die Ursache ist nicht abschließend geklärt.

### Autostart-Ordner öffnen

Die Meldung `Unable to detect a launcher for 'file:///…/.config/autostart'`
bedeutet, dass `xdg-open` oder ein Dateimanager fehlt. Der Ordner wird
trotzdem angelegt. Ansehen im Terminal:

```bash
ls ~/.config/autostart
```

Soll sich der Ordner öffnen, die Programme nachinstallieren:

```bash
sudo apt install xdg-utils nautilus
```

### Firewall einrichten

Für die Firewall-Aktionen muss in `launcher/launcher_config.ini` stehen:

```ini
[elevation]
firewall_install=true
firewall_uninstall=true
```

Der Launcher öffnet dann ein Terminalfenster und führt dort das Skript mit
`sudo` aus. Das Passwort wird im Terminal eingegeben. Er sucht nacheinander
`x-terminal-emulator`, `gnome-terminal`, `konsole`, `xfce4-terminal`,
`mate-terminal`, `lxterminal` und `xterm`.

Unter WSL ist meist keines davon installiert. Der Launcher meldet dann
`Kein Terminal gefunden` und zeigt den fertigen Befehl:

```bash
sudo /bin/bash <Photobox>/launcher/firewall_install.sh --root <Photobox> --launcher <Photobox>/start_launcher.sh
```

Diesen Befehl im WSL-Terminal ausführen. Alternativ ein Terminal installieren,
dann öffnet der Launcher das Fenster selbst:

```bash
sudo apt install xterm
```

`pkexec` ist für die Firewall-Aktionen nicht mehr nötig.
