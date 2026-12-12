# Linux-Releases

Die Skripte werden unter Linux oder WSL ausgefuehrt. Fuer eine finale Ausgabe
ist ein Checkout im Linux-Dateisystem von WSL empfehlenswert, damit Rechte und
symbolische Links unveraendert verarbeitet werden.

```bash
cd /pfad/zur/photo-software/Make_Release_linux
chmod +x build_linux_release.sh Release-bauen-linux-*.sh
./Release-bauen-linux-amd64.sh 1.0
./Release-bauen-linux-arm64.sh 1.0
```

Ohne Archiv-Erstellung pruefen:

```bash
./Release-bauen-linux-amd64.sh --dry-run
./Release-bauen-linux-arm64.sh --dry-run
```

Die beiden Pakete enthalten jeweils genau eine Python-Runtime und nur die
passenden Caddy-, Launcher- und CameraBridge-Binaerdateien. Der Launcher wird
im Paket bewusst auf `nibu-launcher`, `lib/` und `plugins/` abgeflacht.
