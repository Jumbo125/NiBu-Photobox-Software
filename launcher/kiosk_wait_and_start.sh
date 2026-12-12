#!/bin/bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
port=$(configuration caddy_port)

wait_seconds=120
rounds=3
log_file="$PHOTOBOX_ROOT/logs/kiosk.log"
mkdir -p -- "$PHOTOBOX_ROOT/logs"

log() {
    printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$log_file"
}

backend_ready() {
    curl --noproxy '*' -fsS --max-time 1 "http://127.0.0.1:$port/watchdog/_health.txt" >/dev/null 2>&1 &&
        curl --noproxy '*' -fsS --max-time 1 "http://127.0.0.1:$port/pyapi/ping" >/dev/null 2>&1
}

log "Kiosk-Start: warte auf Fotobox (Port $port, bis zu $rounds x ${wait_seconds}s)"

for ((round=1; round<=rounds; round++)); do
    for ((attempt=0; attempt<wait_seconds; attempt++)); do
        if backend_ready; then
            log "Fotobox erreichbar (Runde $round, Versuch $attempt). Öffne Kiosk."
            exec bash "$script_dir/open_app.sh" --kiosk >>"$log_file" 2>&1
        fi
        sleep 1
    done
    log "Fotobox-Webserver nach ${wait_seconds}s noch nicht erreichbar (Runde $round von $rounds)."
done

log "Abbruch: Fotobox-Webserver blieb unerreichbar."
echo "Fotobox-Webserver ist noch nicht erreichbar." >&2
exit 1
