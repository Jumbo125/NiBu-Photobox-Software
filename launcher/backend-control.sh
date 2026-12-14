#!/bin/bash
set -Eeuo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
root=$PHOTOBOX_ROOT
hash=$(printf '%s' "$root" | sha256sum)
prefix="nibu-photobox-${hash:0:16}"
python_dir="$root/booth/tools/python_portable"
api_dir="$root/booth/tools/camerabridge/APIServer"
started=()

unit_name() {
    printf '%s-%s.service' "$prefix" "$1"
}

stop_units() {
    local service unit status
    local -a units=()
    for service in "$@"; do
        unit=$(unit_name "$service")
        if ! status=$(systemctl --user show --property=LoadState --value "$unit"); then
            # Auch bei einer fehlgeschlagenen Statusabfrage die Unit zu stoppen versuchen.
            units+=("$unit")
        elif [[ $status != not-found ]]; then
            units+=("$unit")
        fi
    done
    if ((${#units[@]})); then
        systemctl --user stop -- "${units[@]}"
    fi
}

start_service() {
    local name=$1 dir=$2 unit
    shift 2
    unit=$(unit_name "$name")
    if systemctl --user is-active --quiet "$unit"; then
        printf '%s läuft bereits.\n' "$unit"
        return
    fi
    local output="append:$root/logs/$name.log"
    started=("$name" "${started[@]}")
    if [[ ${NIBU_DEBUG:-} == true ]]; then
        printf 'Starte %s in %s\n' "$unit" "$dir"
    fi
    systemd-run --user --quiet --collect --service-type=exec --unit="$unit" \
        --working-directory="$dir" --setenv="CADDY_PORT=${CADDY_PORT:?}" \
        --setenv="BRIDGE_PORT=$BRIDGE_PORT" --setenv="PY_PORT=$PY_PORT" \
        --setenv=PYTHONUNBUFFERED=1 --property=Restart=on-failure --property=RestartSec=2s \
        --property=KillMode=control-group --property=TimeoutStopSec=15s \
        --property="StandardOutput=$output" \
        --property="StandardError=$output" -- "$@"
    printf '%s gestartet. Log: %s\n' "$unit" "$root/logs/$name.log"
}

program() {
    if [[ -x $root/$1 ]]; then
        printf '%s' "$root/$1"
    else
        command -v "$1"
    fi
}

portable_python() {
    local architecture runtime
    architecture=$(runtime_architecture) || return 1
    runtime="$python_dir/python_linux_$architecture/bin/python3"
    [[ -x $runtime ]] && printf '%s' "$runtime"
}

caddy_program() {
    local candidate
    local -a candidates=()
    case "$(runtime_architecture)" in
        amd64) candidates=(caddy_Amd caddy_amd) ;;
        arm64) candidates=(caddy_arm) ;;
    esac
    for candidate in "${candidates[@]}" caddy; do
        if [[ -f $root/$candidate && -x $root/$candidate ]]; then
            printf '%s' "$root/$candidate"
            return
        fi
    done
    command -v caddy
}

case "${1:-}" in
    start|web)
        bash "$script_dir/init_linux_configs.sh"
        ports=$(configuration read)
        read -r CADDY_PORT BRIDGE_PORT PY_PORT watchdog_port <<< "$ports"
        export CADDY_PORT BRIDGE_PORT PY_PORT
        caddy=$(caddy_program)
        mkdir -p -- "$root/logs"
        trap 'if (("${#started[@]}")); then stop_units "${started[@]}" || true; fi' ERR
        (cd -- "$root" && "$caddy" validate --config "$root/Caddy/Caddyfile" --adapter caddyfile)
        if [[ ${2:-} == --debug ]]; then
            export NIBU_DEBUG=true
        fi
        if [[ $1 == web ]]; then
            stop_units caddy
            start_service caddy "$root" "$caddy" run --config "$root/Caddy/Caddyfile" --adapter caddyfile
            exit 0
        fi
        if python=$(portable_python); then
            : # Release-Runtime: immer passend zur aktuellen CPU-Architektur.
        elif [[ -x $python_dir/.venv/bin/python ]]; then
            python="$python_dir/.venv/bin/python"
        else
            python=$(program python3)
        fi
        api=${NIBU_API_BINARY:-$api_dir/Photobox.Bridge.ApiServer}
        api_dir=$(dirname -- "$api")
        worker_dir="$root/booth/tools/camerabridge/Worker"
        worker=${NIBU_WORKER_BINARY:-$worker_dir/CameraWorker}
        worker_log="$root/logs/Worker_log.txt"
        api_log="$root/logs/ApiServer_log.txt"
        if [[ ! -x $api ]]; then
            printf 'Bridge API fehlt oder ist nicht ausführbar: %s\n' "$api" >&2
            exit 1
        fi
        if [[ ! -x $worker ]]; then
            printf 'Camera Worker fehlt oder ist nicht ausführbar: %s\n' "$worker" >&2
            exit 1
        fi
        mkdir -p -- "$root/logs"
        start_service bridge "$api_dir" "$api" \
            --headless true --one-instance true \
            "--Bridge:BindAddress=127.0.0.1" \
            "--Bridge:Port=$BRIDGE_PORT" \
            "--Bridge:PipeName=Photobox.CameraBridge.CommandPipe" \
            "--Bridge:MjpegPath=/live.mjpg" \
            "--Logging:LogFile=$api_log" \
            "--Worker:ExePath=$worker" \
            "--Worker:Args=--one-instance --no-select --headless --log=$worker_log" \
            "--Worker:AutoStartOnBoot=true" \
            "--Worker:AutoStartWhenUnreachable=true" \
            "--Worker:StartCooldownMs=8000" \
            "--Worker:FailThreshold=3"
        start_service python "$python_dir" "$python" "$python_dir/python_server.py" "$PY_PORT"
        start_service rescue "$python_dir" "$python" "$python_dir/watchdog_server.py"
        start_service caddy "$root" "$caddy" run --config "$root/Caddy/Caddyfile" --adapter caddyfile
        ;;
    stop)
        stop_units caddy rescue python bridge
        ;;
    *)
        exit 2
        ;;
esac
