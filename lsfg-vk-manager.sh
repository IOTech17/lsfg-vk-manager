#!/usr/bin/env bash
# lsfg-vk-manager: install / update / uninstall lsfg-vk (Lossless Scaling Frame
# Generation for Linux) in ~/.local, without root, keeping track of everything it
# creates so that uninstalling restores your home directory to its previous state.
#
# Usage: ./lsfg-vk-manager.sh install [--no-auto-update]
#        ./lsfg-vk-manager.sh uninstall | update | status
#        ./lsfg-vk-manager.sh auto-update on|off
#
# Automatic updates: a daily systemd user timer runs 'update --auto'. When a newer
# stable release exists it is installed (your config is kept) and a desktop
# notification reports the result. If the new version fails its health check, the
# previous one is restored.

set -euo pipefail

# Version installed by 'install' (archive verified with sha256)
VERSION="2.1.0"
SHA256="b406baedd07fe75ef63afea49bf884346a0c85cde3ccd87fedc5da5a91f19cba"
BUILDS="https://builds.lsfg-vk.dev"

# The layer manifests reference ../../../lib, so bin/, lib/ and share/ must share a prefix
PREFIX="$HOME/.local"
STATE="$PREFIX/share/lsfg-vk-installer"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/lsfg-vk"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/lsfg-vk"
TMP_DIR="/tmp/lsfg-vk"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT="lsfg-vk-update"
AUTO=0

# Steam roots: native, Debian/Ubuntu package, Flatpak, Snap
STEAM_ROOTS=(
    "$HOME/.local/share/Steam"
    "$HOME/.steam/steam"
    "$HOME/.steam/debian-installation"
    "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam"
    "$HOME/snap/steam/common/.local/share/Steam"
)

die() {
    echo "ERROR: $*" >&2
    notify -u critical "lsfg-vk update failed" "$*"
    exit 1
}
# Notifications only when the timer runs the update
notify() {
    ((AUTO)) && command -v notify-send >/dev/null \
        && notify-send -a lsfg-vk -i gay.pancake.lsfg-vk-ui "$@" 2>/dev/null
    return 0
}

installed_version() { cat "$STATE/version" 2>/dev/null || echo "$VERSION"; }

# Latest stable release (git development builds are ignored)
# Returns 1 if the site is unreachable, 2 if its page no longer shows the version
latest_release() {
    local page v
    page="$(curl -fsSL --max-time 30 "$BUILDS/")" || return 1
    v="$(grep -oE 'Latest release \([^)]+\)' <<< "$page" | head -1 \
        | sed -E 's/.*\((.*)\)/\1/')" || true
    [[ $v =~ ^[0-9]+(\.[0-9]+)*$ ]] || return 2
    echo "$v"
}

is_newer() { [[ $1 != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" == "$2" ]]; }

# The layer is loaded by every Vulkan app (terminals, GTK4 apps...), so only a
# Wine/Proton process holding it counts as a running game. Replacing the files is
# safe for other apps: they keep the old copy mapped until they exit.
game_running() {
    local m
    for m in $(grep -lsF "$PREFIX/lib/liblsfg-vk-layer" /proc/[0-9]*/maps); do
        grep -qsE '/(ntdll\.so|wine64?-preloader)$' "$m" && return 0
    done
    return 1
}

have_systemd_user() { command -v systemctl >/dev/null && systemctl --user show-environment >/dev/null 2>&1; }

# Every Steam library folder, from each Steam root's libraryfolders.vdf
steam_libraries() {
    local root
    for root in "${STEAM_ROOTS[@]}"; do
        [[ -d $root/steamapps ]] || continue
        echo "$root"
        sed -n 's/^[[:space:]]*"path"[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' \
            "$root/steamapps/libraryfolders.vdf" 2>/dev/null
    done | awk '!seen[$0]++'
}

# Lossless Scaling install folder (holds lsfg-vk.dll on the 'lsfg-vk' beta branch)
find_ls_dir() {
    local lib
    while read -r lib; do
        [[ -d "$lib/steamapps/common/Lossless Scaling" ]] \
            && { echo "$lib/steamapps/common/Lossless Scaling"; return 0; }
    done < <(steam_libraries)
    return 1
}

check_steam() {
    local ls_dir
    if ! ls_dir="$(find_ls_dir)"; then
        echo "WARNING: Lossless Scaling was not found in any Steam library."
        echo "  Install it from Steam (force a Proton version in its properties if needed)."
    elif [[ ! -f "$ls_dir/lsfg-vk.dll" ]]; then
        echo "WARNING: $ls_dir/lsfg-vk.dll is missing."
        echo "  In Steam: Lossless Scaling > Properties > Betas > select 'lsfg-vk'."
    else
        echo "lsfg-vk.dll: OK ($ls_dir)"
    fi
    if [[ -d "$HOME/.var/app/com.valvesoftware.Steam" || -d "$HOME/snap/steam" ]]; then
        echo "NOTE: Flatpak/Snap Steam detected. Games running inside that sandbox do not see"
        echo "  layers installed in ~/.local; this script targets a native Steam install."
    fi
}

# Downloads and extracts a version into $work/x; fills NEW_FILES
# $1 = version, $2 = expected sha256 (empty: no checksum is published, HTTPS only)
fetch() {
    # global (not local): the EXIT trap runs after the function has returned
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
    echo ">> Downloading lsfg-vk $1"
    curl -fsSL --max-time 300 -o "$work/lsfg-vk.tar.xz" "$BUILDS/lsfg-vk-$1.tar.xz" \
        || die "could not download version $1."
    if [[ -n $2 ]]; then
        echo "$2  $work/lsfg-vk.tar.xz" | sha256sum -c --quiet - \
            || die "sha256 mismatch, archive rejected."
    fi
    mkdir "$work/x"
    tar -xJf "$work/lsfg-vk.tar.xz" -C "$work/x" || die "archive $1 is unreadable."
    NEW_FILES="$(cd "$work/x" && find . -type f | sed 's|^\./||' | sort)"
    # An archive without the Vulkan layer is not a usable release
    grep -qx 'lib/liblsfg-vk-layer.so' <<< "$NEW_FILES" \
        && grep -qx 'share/vulkan/implicit_layer.d/VkLayer_LSFGVK_frame_generation.json' <<< "$NEW_FILES" \
        || die "unexpected content in archive $1, nothing was changed."
}

# Prints the parent directories that do not exist yet (removed on uninstall)
new_dirs() {
    local f d out=""
    while read -r f; do
        d="$(dirname "$f")"
        while [[ "$d" != "$PREFIX" && "$d" != / && ! -e "$d" ]]; do
            out+="$d"$'\n'
            d="$(dirname "$d")"
        done
    done
    printf '%s' "$out"
}

copy_files() {
    local f
    while read -r f; do
        install -D -m "$(stat -c %a "$work/x/$f")" "$work/x/$f" "$PREFIX/$f"
        echo "   + $PREFIX/$f"
    done <<< "$NEW_FILES"
}

# A new version may change the config format: check the user's config with it
config_valid() {
    [[ ! -e "$CONFIG_DIR/conf.toml" ]] \
        || "$PREFIX/bin/lsfg-vk-cli" validate -c "$CONFIG_DIR/conf.toml"
}

healthy() {
    local out
    out="$("$PREFIX/bin/lsfg-vk-cli" healthcheck 2>&1)" || return 1
    echo "$out"
    # healthcheck always exits 0: check its message and the layer version instead
    grep -q 'did not find any issues' <<< "$out" \
        && grep -q "Installed lsfg-vk-layer version: *$1\$" <<< "$out"
}

do_install() {
    [[ -e "$STATE/files" ]] && die "lsfg-vk is already installed by this script (run 'uninstall' first)."
    for c in curl tar xz sha256sum install stat; do
        command -v "$c" >/dev/null || die "required command '$c' not found."
    done
    # Another lsfg-vk install (distro package, v1...) would conflict
    if ls /usr/share/vulkan/implicit_layer.d/*LSFG* /usr/local/share/vulkan/implicit_layer.d/*LSFG* \
          /etc/vulkan/implicit_layer.d/*LSFG* >/dev/null 2>&1; then
        die "a system-wide lsfg-vk is already installed; remove it with your package manager first."
    fi

    fetch "$VERSION" "$SHA256"

    # Never overwrite anything that already exists
    local conflicts=""
    while read -r f; do
        [[ -e "$PREFIX/$f" ]] && conflicts+="  $PREFIX/$f"$'\n'
    done <<< "$NEW_FILES"
    [[ -n "$conflicts" ]] && die "these files already exist, nothing was changed:"$'\n'"$conflicts"

    local dirs
    dirs="$(sed "s|^|$PREFIX/|" <<< "$NEW_FILES" | new_dirs)"
    [[ -e "$PREFIX" ]] || dirs+=$'\n'"$PREFIX"

    # Config/cache dirs lsfg-vk creates later, recorded only if they do not exist yet
    # (pre-existing ones are left alone)
    local runtime=""
    for d in "$CONFIG_DIR" "$CACHE_DIR" "$TMP_DIR"; do
        [[ -e "$d" ]] || runtime+="$d"$'\n'
    done

    # The manifest is written BEFORE copying: an interrupted install can still be uninstalled
    [[ -e "$STATE" ]] || dirs+=$'\n'"$STATE"
    mkdir -p "$STATE"
    sed "s|^|$PREFIX/|" <<< "$NEW_FILES" > "$STATE/files"
    grep -v '^$' <<< "$dirs" | sort -u > "$STATE/dirs" || true
    printf '%s' "$runtime" > "$STATE/runtime"
    echo "$VERSION" > "$STATE/version"

    echo ">> Copying files to $PREFIX"
    copy_files

    echo
    healthy "$VERSION" || true
    echo
    if [[ ${1:-} != --no-auto-update ]]; then
        if have_systemd_user; then
            enable_updates
        else
            echo "No systemd user session: automatic updates disabled (run 'update' manually)."
        fi
    fi
    check_steam
    [[ ":$PATH:" == *":$PREFIX/bin:"* ]] || echo "NOTE: $PREFIX/bin is not in your PATH."
    echo "Done. Configure your games with 'Configure lsfg-vk' (app menu) or 'lsfg-vk-ui'."
}

do_update() {
    [[ ${1:-} == --auto ]] && AUTO=1
    [[ -e "$STATE/files" ]] || die "no installation made by this script was found."
    # Run from a newer checkout: the timer uses this version from now on
    if [[ -e "$STATE/units" ]] && copy_outdated; then
        save_copy
        echo "The automatic updates now use this version of the script."
    fi

    local cur latest rc=0
    cur="$(installed_version)"
    latest="$(latest_release)" || rc=$?
    ((rc == 1)) && { echo "Could not reach $BUILDS, will try again later."; exit 0; }
    ((rc)) && die "could not read the latest version on $BUILDS (the page changed?): lsfg-vk-manager needs an update."
    if ! is_newer "$cur" "$latest"; then
        echo "lsfg-vk is up to date ($cur)."
        exit 0
    fi
    # A new major version may need a new Lossless Scaling beta or config changes:
    # the timer only reports it (once), a manual 'update' installs it
    if ((AUTO)) && [[ ${latest%%.*} != "${cur%%.*}" ]]; then
        echo "lsfg-vk $latest is a new major version: run '$0 update' to install it."
        if [[ "$(cat "$STATE/notified" 2>/dev/null)" != "$latest" ]]; then
            notify "lsfg-vk $latest is available" "New major version: read its release notes, then install it with: $0 update"
            echo "$latest" > "$STATE/notified"
        fi
        exit 0
    fi
    # A running game has the layer loaded: wait for the next timer run
    if game_running; then
        echo "lsfg-vk $latest is available, but a game is using it: update postponed."
        notify "lsfg-vk update postponed" "Version $latest is available. It will be installed when no game is using lsfg-vk."
        exit 0
    fi

    echo ">> Updating lsfg-vk: $cur -> $latest"
    fetch "$latest" ""

    # A new file must not overwrite a file that is not ours
    local f
    while read -r f; do
        [[ -e "$PREFIX/$f" ]] && ! grep -qxF "$PREFIX/$f" "$STATE/files" \
            && die "$PREFIX/$f already exists and does not belong to lsfg-vk, nothing was changed."
    done <<< "$NEW_FILES"

    # Back up the current version so it can be restored
    mkdir "$work/old"
    cp "$STATE/files" "$STATE/dirs" "$work/old/"
    while read -r f; do
        [[ -f $f ]] && install -D -m "$(stat -c %a "$f")" "$f" "$work/old/root$f"
        rm -f "$f"
    done < "$STATE/files"

    local added
    added="$(sed "s|^|$PREFIX/|" <<< "$NEW_FILES" | new_dirs)"
    printf '%s' "$added" >> "$STATE/dirs"
    sed "s|^|$PREFIX/|" <<< "$NEW_FILES" > "$STATE/files"
    copy_files

    echo
    local reason=""
    if ! healthy "$latest"; then
        reason="failed the health check"
    elif ! config_valid; then
        reason="rejects your config ($CONFIG_DIR/conf.toml)"
    fi
    if [[ -z $reason ]]; then
        echo "$latest" > "$STATE/version"
        rm -f "$STATE/notified"
        echo
        echo "lsfg-vk updated to $latest. Your config ($CONFIG_DIR) was kept."
        notify "lsfg-vk updated" "Version $latest installed (was $cur). Your config was kept."
    else
        echo ">> Version $latest $reason, restoring version $cur"
        while read -r f; do rm -f "$f"; done < "$STATE/files"
        # Directories created by the new version, deepest first
        [[ -n $added ]] && awk '{ print length, $0 }' <<< "$added" | sort -rn | cut -d' ' -f2- \
            | xargs -r rmdir 2>/dev/null || true
        while read -r f; do
            [[ -f "$work/old/root$f" ]] \
                && install -D -m "$(stat -c %a "$work/old/root$f")" "$work/old/root$f" "$f"
        done < "$work/old/files"
        cp "$work/old/files" "$work/old/dirs" "$STATE/"
        die "version $latest $reason, version $cur was restored."
    fi
}

# Stable copy of this script called by the service (removed on uninstall)
copy_outdated() {
    [[ "$(realpath "$0")" != "$STATE/lsfg-vk-manager.sh" ]] \
        && ! cmp -s "$0" "$STATE/lsfg-vk-manager.sh"
}
save_copy() {
    copy_outdated || return 0
    install -m 755 "$0" "$STATE/lsfg-vk-manager.sh"
}

# Daily systemd user timer running 'update --auto'
enable_updates() {
    [[ -e "$STATE/files" ]] || die "install lsfg-vk first."
    have_systemd_user || die "automatic updates need a systemd user session."
    [[ -e "$STATE/units" ]] && { echo "Automatic updates are already enabled."; return 0; }
    save_copy
    printf '%s\n' "$UNIT_DIR/$UNIT.service" "$UNIT_DIR/$UNIT.timer" | new_dirs >> "$STATE/dirs"
    [[ -e "$UNIT_DIR/timers.target.wants" ]] || echo "$UNIT_DIR/timers.target.wants" >> "$STATE/dirs"
    # Turning updates off and on again records the same directories again
    sort -u -o "$STATE/dirs" "$STATE/dirs"
    printf '%s\n' "$UNIT_DIR/$UNIT.service" "$UNIT_DIR/$UNIT.timer" > "$STATE/units"
    mkdir -p "$UNIT_DIR"
    cat > "$UNIT_DIR/$UNIT.service" <<EOF
[Unit]
Description=Automatic lsfg-vk update (lsfg-vk-manager)
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart="$STATE/lsfg-vk-manager.sh" update --auto
EOF
    cat > "$UNIT_DIR/$UNIT.timer" <<EOF
[Unit]
Description=Daily lsfg-vk update check (lsfg-vk-manager)

[Timer]
OnStartupSec=10min
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF
    systemctl --user daemon-reload
    systemctl --user enable --now "$UNIT.timer"
    echo "Automatic updates enabled (daily check)."
}

disable_updates() {
    [[ -e "$STATE/units" ]] || { echo "Automatic updates are already disabled."; return 0; }
    if have_systemd_user; then
        systemctl --user disable --now "$UNIT.timer" 2>/dev/null || true
    fi
    while read -r f; do rm -f "$f"; done < "$STATE/units"
    rm -f "$UNIT_DIR/timers.target.wants/$UNIT.timer"
    rm -f "$STATE/units" "$STATE/lsfg-vk-manager.sh"
    if have_systemd_user; then
        systemctl --user daemon-reload
        systemctl --user reset-failed "$UNIT.service" 2>/dev/null || true
    fi
    echo "Automatic updates disabled."
}

do_uninstall() {
    [[ -e "$STATE/files" ]] || die "no installation made by this script was found."

    echo ">> Stopping automatic updates"
    disable_updates

    echo ">> Removing installed files"
    while read -r f; do
        [[ -n "$f" ]] || continue
        if [[ -f "$f" || -L "$f" ]]; then rm -f "$f" && echo "   - $f"; fi
    done < "$STATE/files"

    echo ">> Removing config and cache created by lsfg-vk"
    while read -r d; do
        [[ -n "$d" && -e "$d" ]] || continue
        rm -rf "$d" && echo "   - $d"
    done < "$STATE/runtime"

    # Read the directory list before removing $STATE itself
    local dirs
    dirs="$(cat "$STATE/dirs")"
    rm -f "$STATE/files" "$STATE/dirs" "$STATE/runtime" "$STATE/version" "$STATE/notified"

    echo ">> Removing created directories (if empty)"
    # Deepest first
    while read -r d; do
        [[ -n "$d" && -d "$d" ]] || continue
        rmdir "$d" 2>/dev/null && echo "   - $d" || echo "   (kept, not empty) $d"
    done < <(awk '{ print length, $0 }' <<< "$dirs" | sort -rn | cut -d' ' -f2-)

    echo
    echo "lsfg-vk is uninstalled. Left for you to revert if you changed it:"
    echo "  - Steam: Lossless Scaling > Properties > Betas > 'None'."
}

do_status() {
    if [[ -e "$STATE/files" ]]; then
        echo "lsfg-vk $(installed_version) installed by this script:"
        sed 's/^/  /' "$STATE/files"
        echo
        healthy "$(installed_version)" || true
        echo
        local latest
        latest="$(latest_release)" || latest="(could not be read from $BUILDS)"
        echo "Latest stable release: $latest"
        if [[ -e "$STATE/units" ]]; then
            echo "Automatic updates: enabled"
            systemctl --user list-timers "$UNIT.timer" --no-pager 2>/dev/null | sed -n 2p | sed 's/^/  next run: /'
            echo "  log: journalctl --user -u $UNIT"
        else
            echo "Automatic updates: disabled ('$0 auto-update on' to enable)"
        fi
    else
        echo "lsfg-vk is not installed by this script."
    fi
    echo
    check_steam
}

case "${1:-}" in
    install)   do_install "${2:-}" ;;
    uninstall) do_uninstall ;;
    update)    do_update "${2:-}" ;;
    status)    do_status ;;
    auto-update)
        case "${2:-}" in
            on)  enable_updates ;;
            off) disable_updates ;;
            *)   echo "Usage: $0 auto-update on|off"; exit 1 ;;
        esac ;;
    *) echo "Usage: $0 install [--no-auto-update] | uninstall | update | status | auto-update on|off"; exit 1 ;;
esac
