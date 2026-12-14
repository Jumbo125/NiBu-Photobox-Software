#!/bin/bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

# Programme ausführbar machen (z. B. nach dem Entpacken aus einem ZIP).
# Nicht vorhandene Dateien und Ordner werden übersprungen.
for file in \
    "$PHOTOBOX_ROOT/Browser/fotobox-qtwebengine-host" \
    "$PHOTOBOX_ROOT/booth/tools/camerabridge/APIServer/Photobox.Bridge.ApiServer" \
    "$PHOTOBOX_ROOT/booth/tools/camerabridge/Worker/CameraWorker" \
    "$PHOTOBOX_ROOT/booth/tools/camerabridge/Worker/gphoto2" \
    "$PHOTOBOX_ROOT/booth/tools/camerabridge/Cli/CameraBridgeCli" \
    "$PHOTOBOX_ROOT"/booth/tools/python_portable/python_linux_*/bin/* \
    "$PHOTOBOX_ROOT"/caddy "$PHOTOBOX_ROOT"/caddy_*; do
    [[ -f $file ]] && chmod +x "$file" || true
done

configuration preflight
configuration install "$@"
bash "$script_dir/init_linux_configs.sh"
bash "$script_dir/watchdog-task.sh" task_install
