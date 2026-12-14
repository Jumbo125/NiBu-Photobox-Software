#!/bin/bash
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

booth="$PHOTOBOX_ROOT/booth"
config_dir="$booth/config/config"
defaults="$script_dir/linux-defaults"
python_dir="$booth/tools/python_portable"
mkdir -p -- "$config_dir"

json_string() {
    local value=$1 char index
    printf '"'
    for ((index = 0; index < ${#value}; ++index)); do
        char=${value:index:1}
        case $char in
            $'\\'|'"') printf '\\%s' "$char" ;;
            [[:cntrl:]]) printf '\\u%04x' "'$char" ;;
            *) printf '%s' "$char" ;;
        esac
    done
    printf '"'
}

seed_config() (
    local name=$1 target="$config_dir/$1" legacy="$booth/config/$1"
    local temp content placeholder replacement architecture python_path

    [[ ! -f $target ]] || return 0
    temp=$(mktemp "$config_dir/.$name.XXXXXX")
    trap 'rm -f -- "$temp"' EXIT

    if [[ -f $legacy ]]; then
        cat -- "$legacy" > "$temp"
    else
        content=$(< "$defaults/$name")
        case $name in
            config.json)
                architecture=$(runtime_architecture)
                python_path="$python_dir/python_linux_$architecture/bin/python3"
                if [[ ! -x $python_path && -x $python_dir/.venv/bin/python ]]; then
                    python_path="$python_dir/.venv/bin/python"
                fi
                [[ $content == *'"python": {}'* && $content == *'"app": {}'* && $content == *'"activeTemplate": {}'* ]]
                placeholder='"python": {}'
                replacement='"python": {"Path": '"$(json_string "$python_path")"', "renderConfig": '"$(json_string "$config_dir/render_config.json")"'}'
                content=${content/"$placeholder"/"$replacement"}
                placeholder='"app": {}'
                replacement='"app": {"python_server": '"$(json_string "$python_dir/python_server.py")"'}'
                content=${content/"$placeholder"/"$replacement"}
                placeholder='"activeTemplate": {}'
                replacement='"activeTemplate": {"path": '"$(json_string "$booth/activeTemplate/1/")"'}'
                content=${content/"$placeholder"/"$replacement"}
                ;;
            active_event_config.json)
                placeholder='"active_event": {'
                [[ $content == *"$placeholder"* ]]
                replacement="$placeholder"$'\n    '"\"photo_storage_path\": $(json_string "$booth"),"$'\n    '"\"config_path\": $(json_string "$target"),"
                content=${content/"$placeholder"/"$replacement"}
                ;;
        esac
        printf '%s\n' "$content" > "$temp"
    fi

    if ! ln -T -- "$temp" "$target" 2>/dev/null && [[ ! -f $target ]]; then
        printf 'Konfiguration konnte nicht angelegt werden: %s\n' "$target" >&2
        return 1
    fi
)

configure_capture_folder() (
    local config="$booth/tools/camerabridge/Worker/appsettings.json"
    [[ -f $config ]] || return 0

    local temp line capture_folder changed=false
    local default_entry='^([[:blank:]]*"defaultCaptureFolder"[[:blank:]]*:[[:blank:]]*)"captures"(,?[[:space:]]*)$'
    temp=$(mktemp "${config%/*}/.appsettings.json.XXXXXX")
    trap 'rm -f -- "$temp"' EXIT
    capture_folder=$(json_string "$booth/CAPTURE")
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line =~ $default_entry ]]; then
            line=${BASH_REMATCH[1]}$capture_folder${BASH_REMATCH[2]}
            changed=true
        fi
        printf '%s\n' "$line"
    done < "$config" > "$temp"

    if $changed; then
        chmod --reference="$config" "$temp"
        mv -T -- "$temp" "$config"
    fi
)

for config in config.json camera_config.json render_config.json active_event_config.json; do
    seed_config "$config"
done
configure_capture_folder
