#!/bin/bash

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
if [[ ${1:-} == --root ]]; then
    PHOTOBOX_ROOT=${2:?Pfad nach --root erforderlich}
    shift 2
fi
if [[ ${1:-} == --launcher ]]; then
    NIBU_LAUNCHER=${2:?Pfad nach --launcher erforderlich}
    shift 2
fi
PHOTOBOX_ROOT=$(cd -- "${PHOTOBOX_ROOT:-$script_dir/..}" && pwd -P)
if [[ -z ${NIBU_LAUNCHER:-} ]]; then
    if [[ -x ${script_dir%/*}/start_launcher.sh ]]; then
        NIBU_LAUNCHER="${script_dir%/*}/start_launcher.sh"
    else
        NIBU_LAUNCHER="${script_dir%/*}/nibu-launcher"
    fi
fi
export PHOTOBOX_ROOT NIBU_LAUNCHER

configuration() {
    "$NIBU_LAUNCHER" --config --root "$PHOTOBOX_ROOT" "$@"
}

runtime_architecture() {
    case "$(uname -m)" in
        x86_64|amd64) printf '%s' amd64 ;;
        aarch64|arm64) printf '%s' arm64 ;;
        *) return 1 ;;
    esac
}
