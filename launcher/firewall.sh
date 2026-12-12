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
    awk -v tag="$label" '$0 ~ " # " tag "$"' <<< "$rules"
}

target_lines() {
    awk -v target="$port/tcp" '
        $0 ~ "^\\[ *[0-9]+\\] *" target " *(\\(v6\\) *)?ALLOW IN +Anywhere( \\(v6\\))?( +#| *$)"' <<< "$rules"
}

remove_owned() {
    local keep=${1:-} line number
    load_rules
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        if [[ -n $keep && $line =~ ^\[[[:blank:]]*[0-9]+\][[:blank:]]*$keep/tcp[[:blank:]] ]]; then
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
        if [[ $action == firewall_install ]]; then
            if [[ -z $(target_lines) ]]; then
                LC_ALL=C ufw allow "$port/tcp" comment "$label" >&2 || fail "UFW konnte den Caddy-Port nicht freigeben."
                load_rules
            fi
            [[ -n $(target_lines) ]] || fail "UFW meldet keine Freigabe für den Caddy-Port."
            remove_owned "$port"
        fi
        if [[ -n $(target_lines) ]]; then
            printf '{"statusCode":"firewall_ok","allOk":true}\n'
        else
            printf '{"statusCode":"firewall_rules_missing","missingRules":[{"name":"Caddy","port":%d}]}\n' "$port"
            exit 1
        fi
        ;;
    *) exit 2 ;;
esac
