#!/bin/bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

action=${1:-$(basename -- "$0" .sh)}
fail() {
    configuration firewall_error -- "$1"
    exit 2
}

(( EUID == 0 )) || fail "Diese UFW-Aktion benötigt Administratorrechte."

wait_for_dpkg_lock() {
    exec 8>/var/lib/dpkg/lock-frontend
    flock -w 60 8 || fail "dpkg ist dauerhaft durch einen anderen Prozess gesperrt."
    exec 8>&-
}

if ! command -v ufw >/dev/null; then
    echo "WARNUNG: UFW ist nicht installiert, wird jetzt automatisch installiert und aktiviert." >&2
    wait_for_dpkg_lock
    DEBIAN_FRONTEND=noninteractive apt-get update -qq >&2 || fail "UFW konnte nicht installiert werden (apt-get update fehlgeschlagen)."
    wait_for_dpkg_lock
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ufw >&2 || fail "UFW konnte nicht installiert werden."
    command -v ufw >/dev/null || fail "UFW ist nach der Installation weiterhin nicht verfügbar."
    LC_ALL=C ufw --force enable >&2 || fail "UFW konnte nicht aktiviert werden."
fi

hash=$(printf '%s' "$PHOTOBOX_ROOT" | sha256sum)
label="nibu-photobox-${hash:0:16}"

# Serialize changes made by launcher instances.
exec 9>/run/lock/nibu-photobox-ufw.lock
flock -w 8 9 || fail "Eine Firewall-Aktion läuft bereits."

load_rules() {
    rules=$(LC_ALL=C ufw status numbered) || fail "UFW-Status konnte nicht gelesen werden."
    [[ $rules == 'Status: active'* ]] || fail "UFW ist inaktiv."
}

owned_lines() {
    awk -v tag="$label" '
        $0 ~ " # " tag "$" || $0 ~ " # WSL Localhost$"
    ' <<< "$rules"
}

target_lines() {
    awk -v target="$port/tcp" '
        $0 ~ "^\\[ *[0-9]+\\] *" target " *(\\(v6\\) *)?ALLOW IN +Anywhere( \\(v6\\))?( +#| *$)"' <<< "$rules"
}

loopback_lines() {
    awk '
        /loopback0/ && /127\.0\.0\.1/ && /ALLOW IN/ && / # WSL Localhost$/
    ' <<< "$rules"
}

remove_owned() {
    local caddy_port=${1:-} ssh_port=${2:-} line number
    load_rules
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        if [[ -n $caddy_port && $line =~ ^\[[[:blank:]]*[0-9]+\][[:blank:]]*$caddy_port/tcp[[:blank:]] ]] ||
           [[ -n $ssh_port && $line =~ ^\[[[:blank:]]*[0-9]+\][[:blank:]]*$ssh_port/tcp[[:blank:]] ]] ||
           [[ -n $caddy_port && $line == *" # WSL Localhost" ]]; then
            continue
        fi
        number=${line%%]*}
        number=${number//[^0-9]/}
        # Look up the current rule number immediately before deleting it.
        load_rules
        if ! owned_lines | grep -Fx -- "$line" >/dev/null; then
            fail "UFW-Regeln wurden parallel geändert. Bitte erneut prüfen."
        fi
        LC_ALL=C ufw --force delete "$number" >&2 || fail "UFW konnte eine Photobox-Regel nicht entfernen."
    done < <(owned_lines | tac)
}

load_rules
case "$action" in
    firewall_uninstall)
        remove_owned
        echo '{"statusCode":"firewall_removed","allOk":true}'
        ;;
    check_firewall|firewall_install)
        port=$(configuration caddy_port) || fail "Caddy-Port konnte nicht gelesen werden."
        caddy_port=$port
        ssh_port=22
        if [[ $action == firewall_install ]]; then
            if [[ -z $(target_lines) ]]; then
                LC_ALL=C ufw allow "$port/tcp" comment "$label" >&2 || fail "UFW konnte den Caddy-Port nicht freigeben."
                load_rules
            fi
            [[ -n $(target_lines) ]] || fail "UFW meldet keine Freigabe für den Caddy-Port."
            port=$ssh_port
            if [[ -z $(target_lines) ]]; then
                LC_ALL=C ufw allow "$ssh_port/tcp" comment "$label" >&2 || fail "UFW konnte den SSH-Port nicht freigeben."
                load_rules
            fi
            [[ -n $(target_lines) ]] || fail "UFW meldet keine Freigabe fuer den SSH-Port."
            if [[ -z $(loopback_lines) ]]; then
                LC_ALL=C ufw allow in on loopback0 from 127.0.0.1 to 127.0.0.1 comment 'WSL Localhost' >&2 || fail "UFW konnte die WSL-Loopback-Regel nicht freigeben."
                load_rules
            fi
            [[ -n $(loopback_lines) ]] || fail "UFW meldet keine WSL-Loopback-Regel."
            port=$caddy_port
            remove_owned "$caddy_port" "$ssh_port"
        fi
        caddy_rule=$(target_lines)
        port=$ssh_port
        ssh_rule=$(target_lines)
        loopback_rule=$(loopback_lines)
        port=$caddy_port
        if [[ -n $caddy_rule && -n $ssh_rule && -n $loopback_rule ]]; then
            printf '{"statusCode":"firewall_ok","allOk":true}\n'
        else
            missing_rules=()
            [[ -n $caddy_rule ]] || missing_rules+=("{\"name\":\"Caddy\",\"port\":$caddy_port}")
            [[ -n $ssh_rule ]] || missing_rules+=("{\"name\":\"SSH\",\"port\":$ssh_port}")
            [[ -n $loopback_rule ]] || missing_rules+=("{\"name\":\"WSL Localhost\",\"interface\":\"loopback0\"}")
            printf '{"statusCode":"firewall_rules_missing","missingRules":['
            (IFS=,; printf '%s' "${missing_rules[*]}")
            printf ']}\n'
            exit 1
        fi
        ;;
    *) exit 2 ;;
esac
