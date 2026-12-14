#!/usr/bin/env bash
# Builds one complete, architecture-specific NiBu Linux ZIP from a Linux host.
set -euo pipefail

if (($# < 1)); then
    printf 'Usage: %s <amd64|arm64> [version] [--dry-run]\n' "${0##*/}" >&2
    exit 2
fi

architecture=$1
shift
case "$architecture" in
    amd64)
        launcher_root='launcher/linux-amd64'
        launcher_binary='nibu-launcher_amd'
        launcher_library='amd'
        caddy_source='caddy_amd'
        python_runtime='python_linux_amd64'
        foreign_python_runtime='python_linux_arm64'
        bridge_runtime='linux-x64'
        foreign_tokens=(python_linux_arm64 linux-arm64 nibu-launcher_arm caddy_arm)
        ;;
    arm64)
        launcher_root='launcher/linux-arm64'
        launcher_binary='nibu-launcher_arm'
        launcher_library='arm'
        caddy_source='caddy_arm'
        python_runtime='python_linux_arm64'
        foreign_python_runtime='python_linux_amd64'
        bridge_runtime='linux-arm64'
        foreign_tokens=(python_linux_amd64 linux-x64 nibu-launcher_amd caddy_amd)
        ;;
    *)
        printf 'Unbekannte Architektur: %s (erlaubt: amd64, arm64)\n' "$architecture" >&2
        exit 2
        ;;
esac

version='dryrun'
dry_run=false
while (($#)); do
    case "$1" in
        --dry-run) dry_run=true ;;
        *)
            if [[ $version != dryrun ]]; then
                printf 'Unerwartetes Argument: %s\n' "$1" >&2
                exit 2
            fi
            version=$1
            ;;
    esac
    shift
done
if [[ ! $version =~ ^[0-9A-Za-z][0-9A-Za-z._-]*$ ]]; then
    printf 'Ungueltige Versionsnummer: %s\n' "$version" >&2
    exit 2
fi

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd -- "$script_dir/.." && pwd -P)
browser_root="browser/linux-$architecture"

exclude_dirs=(
    .git .agents .claude .vscode .github DEV test Make_Release Make_Release_linux
    dumps screenshots Debug config-skizze logs photos php browser
    autologWin Dimmer
    'booth/api' 'booth/config/config' 'booth/.ACTIVE_SESSION_TMP' 'booth/CAPTURE'
    'booth/EVENTS' 'booth/uploads' 'booth/templates' 'booth/activeTemplate'
    'booth/photos' 'booth/logs' 'booth/tools/camerabridge'
    'booth/tools/camerabridge_linux' 'booth/tools/python_portable/python_windows'
    "booth/tools/python_portable/$foreign_python_runtime"
    'launcher/linux-amd64' 'launcher/linux-arm64' 'launcher/edge_kiosk_profile'
    'launcher/logs' 'launcher/Watchdog_flags' 'Caddy/cache' 'Caddy/config' 'Caddy/data'
)
exclude_files=(
    NiBuLauncher.exe caddy_windows_amd64.exe caddy_amd caddy_arm start_launcher.sh
    Launcher.exe.txt NibuBox_Autostart.lnk
    'booth/tools/python_portable/autostart_win.py'
    'booth/tools/python_portable/task_planer_service_win.py'
    'booth/tools/python_portable/windows_dnp.py'
    changes.md changes_2026-08-25.md changes_datum.md debug.log run_php_fcgi.ps1
    EDSDKv132010W.zip 'booth/phpinfo.php'
    'booth/tools/python_portable/bootstrap_linux_runtimes.sh'
)
if [[ $architecture == amd64 ]]; then
    exclude_files+=('booth/tools/python_portable/install_requirements_linux_arm64_cross.sh')
else
    exclude_files+=('booth/tools/python_portable/install_requirements_linux_amd64.sh')
fi
exclude_patterns=(
    '*.exe' '*.dll' '*.pdb' '*.bat' '*.cmd' '*.ps1' '*.lnk' '*.php' '*.bak'
    '*.bak.*' '*.lock' '*.log' '*.dmp' desktop.ini 'ApiServer_log*.txt' 'Worker_log*.txt'
)
config_seed_paths=(
    launcher/init_linux_configs.sh
    launcher/linux-defaults/config.json
    launcher/linux-defaults/camera_config.json
    launcher/linux-defaults/render_config.json
    launcher/linux-defaults/active_event_config.json
)
required_common=(
    Caddy/Caddyfile booth/index.html booth/editor/editor.html
    booth/tools/python_portable/python_server.py booth/tools/python_portable/watchdog_server.py
    launcher/backend-control.sh launcher/common.sh launcher/install.sh
    "${config_seed_paths[@]}"
)
required_architecture=(
    "$caddy_source" "$launcher_root/$launcher_binary" "$launcher_root/start_launcher.sh"
    "$launcher_root/lib/$launcher_library" "$launcher_root/plugins/$launcher_library"
    "$launcher_root/lib/$launcher_library/libQt6Core.so.6"
    "$launcher_root/plugins/$launcher_library/platforms/libqxcb.so"
    "$browser_root/fotobox-qtwebengine-host"
    "booth/tools/python_portable/$python_runtime/bin/python3"
    'booth/tools/camerabridge_linux/stream.html'
    "booth/tools/camerabridge_linux/APIServer/$bridge_runtime/Photobox.Bridge.ApiServer"
    "booth/tools/camerabridge_linux/Worker/$bridge_runtime/CameraWorker"
    "booth/tools/camerabridge_linux/Cli/$bridge_runtime/CameraBridgeCli"
)

for path in "${required_common[@]}" "${required_architecture[@]}"; do
    [[ -e $root/$path ]] || { printf 'Fehlende Pflichtquelle: %s\n' "$path" >&2; exit 1; }
done

declare -a sources=() package_paths=()
declare -A known_paths=()
declare -A staged_symlink_targets=()

is_excluded() {
    local relative=$1 candidate pattern
    for candidate in "${exclude_dirs[@]}"; do
        [[ $relative == "$candidate" || $relative == "$candidate"/* ]] && return 0
    done
    for candidate in "${exclude_files[@]}"; do
        [[ $relative == "$candidate" ]] && return 0
    done
    local name=${relative##*/}
    for pattern in "${exclude_patterns[@]}"; do
        [[ $name == $pattern ]] && return 0
    done
    return 1
}

add_file() {
    local source=$1 destination=$2
    [[ -f $source || -L $source ]] || { printf 'Fehlende Quelldatei: %s\n' "$source" >&2; exit 1; }
    destination=${destination#./}
    [[ -z ${known_paths[$destination]+present} ]] || { printf 'Doppelter Paketpfad: %s\n' "$destination" >&2; exit 1; }
    known_paths[$destination]=1
    sources+=("$source")
    package_paths+=("$destination")
    # Unter NTFS liegen die gphoto2-Symlinks als 0-Byte-Dateien vor. Das
    # versionierte Ziel ist daneben vorhanden und wird im Staging als Link
    # wiederhergestellt, ohne die Quelldateien zu aendern.
    if [[ $source == */gphoto2/lib/*.so.* && ! -L $source && ! -s $source ]]; then
        local -a candidates=()
        mapfile -t candidates < <(find "${source%/*}" -maxdepth 1 -type f -size +0 -name "${source##*/}.*" -printf '%f\n')
        if ((${#candidates[@]} != 1)); then
            printf 'Kann den verlorenen Symlink nicht eindeutig wiederherstellen: %s\n' "$source" >&2
            exit 1
        fi
        staged_symlink_targets[$destination]=${candidates[0]}
    fi
}

add_generated_file() {
    local destination=$1
    [[ -z ${known_paths[$destination]+present} ]] || { printf 'Doppelter Paketpfad: %s\n' "$destination" >&2; exit 1; }
    known_paths[$destination]=1
    sources+=('')
    package_paths+=("$destination")
}

add_tree() {
    local source_directory=$1 destination_directory=$2 source relative
    while IFS= read -r -d '' source; do
        relative=${source#"$source_directory"/}
        add_file "$source" "$destination_directory/$relative"
    done < <(find "$source_directory" \( -type f -o -type l \) -print0)
}

printf '=== NiBu Linux %s Release Builder ===\n' "$architecture"
printf 'Sammle gemeinsame Linux-Dateien...\n'
skipped=0
while IFS= read -r -d '' source; do
    relative=${source#"$root"/}
    if is_excluded "$relative"; then
        ((skipped += 1))
        continue
    fi
    add_file "$source" "$relative"
done < <(find "$root" \( -type f -o -type l \) -print0)

# The selected architecture is flattened deliberately for the runtime layout.
add_file "$root/$caddy_source" caddy
add_file "$root/$launcher_root/$launcher_binary" nibu-launcher
add_tree "$root/$launcher_root/lib/$launcher_library" lib
add_tree "$root/$launcher_root/plugins/$launcher_library" plugins
add_tree "$root/$browser_root" browser
for component in APIServer Worker Cli; do
    add_tree "$root/booth/tools/camerabridge_linux/$component/$bridge_runtime" "booth/tools/camerabridge/$component"
done
add_file "$root/booth/tools/camerabridge_linux/stream.html" 'booth/tools/camerabridge/stream.html'
# booth/uploads bleibt ausgeschlossen (Nutzdaten); nur die Standard-Hintergruende
# kommen wie beim Windows-Release mit ins Paket.
for upload in \
    .gitkeep \
    Desktop_Hintergrund2_20260114_131234_6504.jpg \
    Desktop_Hintergrund_Neu_20260114_130744_eff4.jpg \
    Desktop_Hintergrund_Neu_20260114_131244_51d3.jpg \
    Desktop_Hintergrund_Neu_20260114_131244_51d3_20260120_150640_f6fa.jpg; do
    add_file "$root/booth/uploads/$upload" "booth/uploads/$upload"
done
add_generated_file start_launcher.sh

required_package_paths=(
    start_launcher.sh nibu-launcher caddy lib plugins Caddy/Caddyfile booth/index.html
    lib/libQt6Core.so.6 plugins/platforms/libqxcb.so
    browser/fotobox-qtwebengine-host
    booth/editor/editor.html booth/tools/python_portable/python_server.py
    booth/tools/python_portable/watchdog_server.py
    booth/tools/camerabridge/APIServer/Photobox.Bridge.ApiServer
    booth/tools/camerabridge/Worker/CameraWorker booth/tools/camerabridge/Cli/CameraBridgeCli
    launcher/backend-control.sh launcher/common.sh launcher/install.sh
    "${config_seed_paths[@]}"
)
for required in "${required_package_paths[@]}"; do
    found=false
    for destination in "${package_paths[@]}"; do
        [[ $destination == "$required" || $destination == "$required"/* ]] && { found=true; break; }
    done
    $found || { printf 'Pfad fehlt im Paket: %s\n' "$required" >&2; exit 1; }
done
for token in "${foreign_tokens[@]}"; do
    for destination in "${package_paths[@]}"; do
        [[ $destination == *"$token"* ]] && { printf 'Fremde Architektur im Paketpfad: %s\n' "$token" >&2; exit 1; }
    done
done
for destination in "${package_paths[@]}"; do
    [[ $destination =~ ^(lib|plugins)/(amd|arm)(/|$) ]] && { printf 'Launcher-Paket enthält noch einen Architektur-Zwischenordner: %s\n' "$destination" >&2; exit 1; }
    [[ $destination =~ \.(exe|dll)$ || $destination =~ [Ww]eb[Vv]iew2 ]] && { printf 'Windows-Datei im Linux-Paket: %s\n' "$destination" >&2; exit 1; }
done

size_bytes=0
for source in "${sources[@]}"; do
    [[ -n $source ]] && ((size_bytes += $(stat -c '%s' -- "$source")))
done
printf '  %s Dateien (%s MB) werden eingepackt, %s uebersprungen.\n' "${#package_paths[@]}" "$((size_bytes / 1024 / 1024))" "$skipped"
printf '  Architektur: %s\n' "$architecture"
printf '  Python: booth/tools/python_portable/%s\n' "$python_runtime"
printf '  Launcher: nibu-launcher, lib/, plugins/ (ohne Architektur-Zwischenordner)\n'
printf '  Browser: %s -> browser/\n' "$browser_root"
printf '  gphoto2-Symlinks fuer das Staging: %s\n' "${#staged_symlink_targets[@]}"

if $dry_run; then
    printf '=== DRY RUN: Es wurde kein Archiv erstellt. ===\n'
    exit 0
fi

command -v tar >/dev/null || { printf 'Das Paket "tar" wird fuer die Release-Erstellung benoetigt.\n' >&2; exit 1; }
stage=$(mktemp -d "${TMPDIR:-/tmp}/nibu-release.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
for index in "${!package_paths[@]}"; do
    destination=${package_paths[$index]}
    source=${sources[$index]}
    target="$stage/$destination"
    mkdir -p -- "${target%/*}"
    if [[ -n $source ]]; then
        if [[ -n ${staged_symlink_targets[$destination]+present} ]]; then
            ln -s -- "${staged_symlink_targets[$destination]}" "$target"
        else
            cp -a -- "$source" "$target"
        fi
    else
        cat > "$target" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
if [[ ! -x $root/nibu-launcher ]]; then
    printf 'Launcher fehlt: %s/nibu-launcher\n' "$root" >&2
    exit 1
fi

export NIBU_LAUNCHER_ENTRY="$root/start_launcher.sh"
if [[ -f $root/lib/libQt6Core.so.6 ]]; then
    if [[ ${1:-} != --config && ! -d $root/plugins/platforms ]]; then
        printf 'Qt-Plattformplugins fehlen unter %s/plugins/platforms.\n' "$root" >&2
        exit 1
    fi
    export NIBU_ORIGINAL_LD_LIBRARY_PATH=${LD_LIBRARY_PATH-}
    export NIBU_ORIGINAL_QT_PLUGIN_PATH=${QT_PLUGIN_PATH-}
    export NIBU_QT_PLUGIN_DIR="$root/plugins"
    export LD_LIBRARY_PATH="$root/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export QT_PLUGIN_PATH="$NIBU_QT_PLUGIN_DIR"
fi

exec "$root/nibu-launcher" "$@"
EOF
    fi
    case "$destination" in
        *.sh|start_launcher.sh|nibu-launcher|caddy|browser/fotobox-qtwebengine-host|\
        booth/tools/camerabridge/APIServer/Photobox.Bridge.ApiServer|\
        booth/tools/camerabridge/Worker/CameraWorker|\
        booth/tools/camerabridge/Cli/CameraBridgeCli|\
        booth/tools/python_portable/python_linux_*/bin/*)
            # Symlinks (z. B. idle3 -> idle3.14) koennen vor ihrem Ziel
            # im Staging landen. Ihre Rechte werden nicht veraendert.
            [[ -L $target ]] || chmod 755 -- "$target"
            ;;
    esac
done

output_dir="$script_dir/Release/$architecture"
mkdir -p -- "$output_dir"
archive_path="$output_dir/NiBu_Photobox_linux_${architecture}_v${version}_$(date +%d_%m_%Y).tar.gz"
rm -f -- "$archive_path"
tar -czf "$archive_path" -C "$stage" .

# Die Launcher-Runtime kommt aus launcher/linux-<arch>/lib/<runtime> bzw.
# plugins/<runtime>, wird im Release aber bewusst nach lib/ und plugins/
# abgeflacht. Die Kontrolle des fertigen Archivs verhindert stille, unvoll-
# staendige Releases, etwa wenn sich die Staging-Logik spaeter aendert.
archive_entries=$(tar -tzf "$archive_path")
for required in lib/libQt6Core.so.6 plugins/platforms/libqxcb.so; do
    if ! grep -Fxq "./$required" <<<"$archive_entries"; then
        printf 'Pfad fehlt im fertigen Archiv: %s\n' "$required" >&2
        exit 1
    fi
done
printf 'Archiv erstellt: %s\n' "$archive_path"
