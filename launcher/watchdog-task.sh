#!/bin/bash
set -euo pipefail

root=${PHOTOBOX_ROOT:?}
launcher=${NIBU_LAUNCHER:?}
config_dir=${XDG_CONFIG_HOME:-"$HOME/.config"}/systemd/user

# Ensure a user systemd/D-Bus session exists even when run without an
# interactive login (e.g. as root from a non-graphical context).
if [[ -z ${XDG_RUNTIME_DIR:-} || -z ${DBUS_SESSION_BUS_ADDRESS:-} ]]; then
    loginctl enable-linger "$(id -un)" >/dev/null 2>&1 || true
    export XDG_RUNTIME_DIR="/run/user/$(id -u)"
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
    tries=10
    while [[ ! -S $XDG_RUNTIME_DIR/bus ]]; do
        (( tries-- > 0 )) || { echo "User-D-Bus-Session konnte nicht gestartet werden." >&2; exit 2; }
        sleep 1
    done
fi
hash=$(printf '%s' "$root" | sha256sum)
unit="nibu-photobox-watchdog-${hash:0:16}.service"
unit_path="$config_dir/$unit"

# Quote a single ExecStart argument for systemd's parser and expansion.
unit_argument() {
    local value=$1
    [[ $value != *$'\n'* && $value != *$'\r'* ]] || return 1
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//%/%%}
    value=${value//\$/\$\$}
    printf '"%s"' "$value"
}

case "${1:-}" in
    task_install)
        if [[ ! -x $launcher ]]; then
            printf 'Launcher fehlt oder ist nicht ausführbar: %s\n' "$launcher" >&2
            exit 2
        fi
        launcher_arg=$(unit_argument "$launcher")
        root_arg=$(unit_argument "$root")
        mkdir -p -- "$config_dir"
        tmp=$(mktemp "$config_dir/.nibu-watchdog.XXXXXX")
        trap 'rm -f -- "$tmp"' EXIT
        cat > "$tmp" <<UNIT
[Unit]
Description=NiBu Photobox Watchdog

[Service]
Type=simple
ExecStart=$launcher_arg --watchdog --root $root_arg
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=default.target
UNIT
        chmod 644 "$tmp"
        mv -f -- "$tmp" "$unit_path"
        systemctl --user daemon-reload
        systemctl --user enable "$unit"
        systemctl --user restart "$unit"
        ;;
    task_uninstall)
        if [[ -f $unit_path ]]; then
            systemctl --user disable --now "$unit"
            rm -- "$unit_path"
            systemctl --user daemon-reload
        fi
        ;;
    task_start)
        systemctl --user enable --now "$unit"
        ;;
    task_stop)
        systemctl --user disable --now "$unit"
        ;;
    check_task)
        if [[ -f $unit_path ]]; then
            state=$(systemctl --user is-active "$unit" 2>/dev/null || true)
            case "$state" in
                active|activating|inactive|deactivating|failed) ;;
                *) state=unknown ;;
            esac
            printf '{"statusCode":"task_installed","taskName":"%s","activeState":"%s"}\n' "$unit" "$state"
        else
            printf '{"statusCode":"task_not_installed","taskName":"%s"}\n' "$unit"
            exit 1
        fi
        ;;
    *)
        exit 2
        ;;
esac
