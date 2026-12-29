#!/usr/bin/env bash
# install.sh: one command to turn a minimal Hyprland system into the SekaiPop desktop.
#
# What it does:
#   1. dependencies   packages, fonts, services, groups     (runs install-deps.sh)
#   2. the rice       copied to ~/.config/quickshell/sekaipop
#   3. Hyprland       a ready configuration in ~/.config/hypr (keybinds, rules, autostart),
#                     so after a re-login the shell simply starts. monitors.lua is not shipped:
#                     your own is kept, otherwise one is made for the screens connected now.
# Your old Hyprland config is never deleted: it is moved to ~/.config/hypr.sekaipop-backup-<time>
# and  ./install.sh --restore  puts it back.
#
# Usage:  ./install.sh [options] [-- options for install-deps.sh]
#   --dry-run           show what would happen, change nothing
#   --yes               no questions
#   --check             run read-only dependency check (check-deps.sh) and exit
#   --check-core        run read-only core dependency check (check-deps.sh --core) and exit
#   --rice DIR          the sekaipop folder (default: ./sekaipop next to this script)
#   --hypr MODE         full   = install the preconfigured Hyprland config (default for a new setup)
#                       merge  = keep YOUR config, only add a small sekaipop_session file to it
#                       skip   = do not touch Hyprland at all
#   --kitty MODE        keep   = keep the current Kitty theme choice
#                       enable = opt in to SekaiPop's Kitty colours (via running shell / Settings)
#   --restore-kitty     remove only SekaiPop's Kitty colour integration and exit
#   --no-deps           do not install packages / services (only copy files)
#   --no-gcal           skip building/wiring Google Calendar sync (gcal-sync)
#   --with-tests        also copy the developer tests folder
#   --restore           put back the Hyprland config that was backed up by the last run
#   -h, --help          show this help and exit
#
# Run as your normal user (it uses sudo where needed). Needs Arch / CachyOS / EndeavourOS for the packages.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)

# ---- defaults -------------------------------------------------------------------------------
REPLACED=0
DRY=0
YES=0
RICE=""
HYPR=auto
KITTY=auto
NODEPS=0
NO_GCAL=0
WITH_TESTS=0
RESTORE=0
RESTORE_KITTY=0
CHECK=0
CHECK_CORE=0
DEPS_ARGS=()

FIRST_INSTALL=0
VERSION=unknown
HV=""
HAVE_CFG=0
SRC_HYPR="$HERE/hypr"
IS_ARCH=0
FAILED=()
STAGE_DIRS=()

# ---- UI & common helpers --------------------------------------------------------------------
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    B=$'\e[1m'; D=$'\e[2m'; Z=$'\e[0m'
    C=$'\e[38;5;80m'; PK=$'\e[38;5;211m'; Y=$'\e[38;5;221m'; R=$'\e[38;5;203m'; GR=$'\e[38;5;114m'
else
    B=; D=; Z=; C=; PK=; Y=; R=; GR=
fi
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) UI_UTF=1 ;; *) UI_UTF=0 ;; esac
[ "${TERM:-}" = linux ] && UI_UTF=0
if [ "$UI_UTF" = 1 ]; then
    G_OK='✔'; G_BAD='✘'; G_DOT='•'; G_ARR='›'; G_HR='─'; G_TL='╭'; G_TR='╮'; G_BL='╰'; G_BR='╯'; G_V='│'; G_NOTE='♪'
else
    G_OK='+'; G_BAD='x'; G_DOT='-'; G_ARR='>'; G_HR='-'; G_TL='+'; G_TR='+'; G_BL='+'; G_BR='+'; G_V='|'; G_NOTE='*'
fi
UI_W=$(tput cols 2>/dev/null || echo 72); case "$UI_W" in ''|*[!0-9]*) UI_W=72 ;; esac
[ "$UI_W" -gt 76 ] && UI_W=76; [ "$UI_W" -lt 56 ] && UI_W=56
UI_BW=50

rep() { local i s=""; for ((i = 0; i < $2; i++)); do s+=$1; done; printf '%s' "$s"; }
step() { local n=$((UI_W - ${#1} - 5)); [ "$n" -lt 3 ] && n=3
    printf '\n%s%s%s %s%s%s %s%s%s\n' "$C" "$G_HR$G_HR" "$Z" "$B" "$1" "$Z" "$D" "$(rep "$G_HR" "$n")" "$Z"; }
info() { printf '  %s%s%s %s\n' "$D" "$G_DOT" "$Z" "$1"; }
ok()   { printf '  %s%s%s %s\n' "$GR" "$G_OK" "$Z" "$1"; }
warn() { printf '  %s!%s %s%s%s\n' "$Y" "$Z" "$Y" "$1" "$Z"; }
fail() { printf '  %s%s%s %s%s%s\n' "$R" "$G_BAD" "$Z" "$R" "$1" "$Z"; FAILED+=("$1"); }
boxrow() { local t=$1 col=${2:-} plain=${1//"$G_NOTE"/x} pad; pad=$((UI_BW - ${#plain})); [ "$pad" -lt 0 ] && pad=0
    printf '  %s%s%s%s%s%s%*s%s%s%s\n' "$PK" "$G_V" "$Z" "$col" "$t" "$Z" "$pad" "" "$PK" "$G_V" "$Z"; }
banner() { # banner <title> <subtitle>
    printf '\n  %s%s%s%s\n' "$PK" "$G_TL" "$(rep "$G_HR" "$UI_BW")" "$G_TR$Z"
    boxrow "  $G_NOTE  $1" "$B"
    boxrow "     $2" "$D"
    printf '  %s%s%s%s\n' "$PK" "$G_BL" "$(rep "$G_HR" "$UI_BW")" "$G_BR$Z"
}
result() { # result ok|bad <text>
    local col=$GR sym=$G_OK; [ "$1" = bad ] && { col=$R; sym=$G_BAD; }
    printf '\n  %s%s %s%s\n' "$col$B" "$sym" "$2" "$Z"
}
nx() { printf '  %s%s%s %s\n' "$PK" "$G_ARR" "$Z" "$1"; }
have() { command -v "$1" >/dev/null 2>&1; }
run() {
    if [ "$DRY" = 1 ]; then printf '  %s%s%s %swould run%s' "$PK" "$G_ARR" "$Z" "$D" "$Z"; printf ' %q' "$@"; printf '\n'; return 0; fi
    "$@"
}
ask() { # ask <question>: yes by default; always yes with --yes / --dry-run
    { [ "$YES" = 1 ] || [ "$DRY" = 1 ]; } && return 0
    local a; read -r -p "  ${PK}?${Z} $1 ${D}[Y/n]${Z} " a; case "$a" in n|N|no|No) return 1 ;; *) return 0 ;; esac
}
ver_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]; }   # ver_ge A B: A >= B

register_stage() { STAGE_DIRS+=("$1"); }
cleanup() {
    local d
    for d in "${STAGE_DIRS[@]}"; do
        [ -n "$d" ] && [ -e "$d" ] && rm -rf "$d"
    done
}
trap cleanup EXIT INT TERM

# ---- CLI parsing & validation ---------------------------------------------------------------
parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) DRY=1 ;;
            --yes|-y) YES=1 ;;
            --check) CHECK=1 ;;
            --check-core) CHECK=1; CHECK_CORE=1 ;;
            --rice)
                [ $# -ge 2 ] && [ -n "${2:-}" ] || { echo "--rice requires a directory" >&2; exit 2; }
                shift; RICE=$1 ;;
            --hypr)
                [ $# -ge 2 ] || { echo "--hypr needs full|merge|skip" >&2; exit 2; }
                shift; HYPR=$1
                case "$HYPR" in full|merge|skip) ;; *) echo "--hypr needs full|merge|skip" >&2; exit 2 ;; esac ;;
            --kitty)
                [ $# -ge 2 ] || { echo "--kitty needs keep|enable" >&2; exit 2; }
                shift; KITTY=$1
                case "$KITTY" in keep|enable) ;; *) echo "--kitty needs keep|enable" >&2; exit 2 ;; esac ;;
            --restore-kitty) RESTORE_KITTY=1 ;;
            --no-deps) NODEPS=1 ;;
            --no-gcal) NO_GCAL=1 ;;
            --with-tests) WITH_TESTS=1 ;;
            --restore) RESTORE=1 ;;
            -h|--help) sed -n '2,32p' "$0"; exit 0 ;;
            --) shift; DEPS_ARGS=("$@"); break ;;
            *) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
        esac
        shift
    done

    if [ "$RESTORE" = 1 ] && [ "$HYPR" = skip ]; then
        echo "--restore cannot be combined with --hypr skip." >&2
        exit 2
    fi
    if [ "$RESTORE" = 1 ] && [ "$RESTORE_KITTY" = 1 ]; then
        echo "--restore cannot be combined with --restore-kitty." >&2
        exit 2
    fi
    if [ "$CHECK" = 1 ] && { [ "$RESTORE" = 1 ] || [ "$RESTORE_KITTY" = 1 ]; }; then
        echo "--check cannot be combined with --restore or --restore-kitty." >&2
        exit 2
    fi
}

# ---- Environment & runtime detection --------------------------------------------------------
init_env() {
    CFG=${XDG_CONFIG_HOME:-$HOME/.config}
    STATE_DIR=${XDG_STATE_HOME:-$HOME/.local/state}
    CACHE_DIR=${XDG_CACHE_HOME:-$HOME/.cache}
    DATA_DIR=${XDG_DATA_HOME:-$HOME/.local/share}
    BIN_DIR="$HOME/.local/bin"
    HYPR_DEST="$CFG/hypr"
    QS_DEST="$CFG/quickshell/sekaipop"
    TS=$(date +%Y%m%d-%H%M%S)
    export XDG_CONFIG_HOME="$CFG" XDG_STATE_HOME="$STATE_DIR" XDG_CACHE_HOME="$CACHE_DIR" XDG_DATA_HOME="$DATA_DIR"
}

hypr_running() { [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && have hyprctl && hyprctl version >/dev/null 2>&1; }

shell_running() {
    if have qs && [ -e "$QS_DEST/shell.qml" ]; then
        local out
        if out=$(qs list -p "$QS_DEST" 2>/dev/null); then
            printf '%s\n' "$out" | grep -q "Instance " && return 0
            return 1
        fi
    fi
    pgrep -f '[q]s[[:space:]].*sekaipop|[q]uickshell[[:space:]].*sekaipop' >/dev/null 2>&1
}

restart_shell() {
    local i=0
    if have qs; then
        [ -e "$QS_DEST/shell.qml" ] && qs kill -p "$QS_DEST" >/dev/null 2>&1 || true
        qs kill -c sekaipop >/dev/null 2>&1 || true
    fi
    while shell_running && [ "$i" -lt 20 ]; do
        sleep 0.1
        i=$((i + 1))
    done
    if shell_running; then
        pkill -x qs >/dev/null 2>&1 || pkill -x quickshell >/dev/null 2>&1 || true
        i=0
        while shell_running && [ "$i" -lt 10 ]; do
            sleep 0.1
            i=$((i + 1))
        done
    fi
    if have qs; then
        setsid -f qs -c sekaipop >/dev/null 2>&1 && ok "shell restarted on the new files" || warn "could not launch qs -c sekaipop"
    else
        warn "qs not found; start the shell manually once installed"
    fi
}

resolve_rice() {
    local c
    if [ -n "$RICE" ]; then
        [ -f "$RICE/shell.qml" ] || return 1
        RICE=$(cd "$RICE" && pwd)
        return 0
    fi
    for c in "$HERE/sekaipop" "$HERE/../sekaipop" "$HERE"; do
        if [ -f "$c/shell.qml" ]; then
            RICE=$(cd "$c" && pwd)
            return 0
        fi
    done
    return 1
}

detect_qt_version() {
    local q v=""
    for q in qmake6 qmake-qt6 qtpaths6; do
        if have "$q"; then
            v=$("$q" -query QT_VERSION 2>/dev/null || "$q" --qt-version 2>/dev/null || true)
            v=$(printf '%s\n' "$v" | grep -oE '^[0-9]+\.[0-9]+' | head -n1 || true)
            [ -n "$v" ] && { printf '%s' "$v"; return 0; }
        fi
    done
    if have pacman; then
        v=$(pacman -Q qt6-base 2>/dev/null | awk '{print $2}' | grep -oE '^[0-9]+\.[0-9]+' | head -n1 || true)
        [ -n "$v" ] && { printf '%s' "$v"; return 0; }
    fi
    return 1
}

# ---- Subcommands: --check, --restore-kitty, --restore, migration ---------------------------
run_check() {
    [ -f "$HERE/check-deps.sh" ] || { echo "check-deps.sh is missing next to install.sh." >&2; exit 1; }
    local flags=()
    [ "$CHECK_CORE" = 1 ] && flags+=(--core)
    [ -n "${NO_COLOR:-}" ] && flags+=(--no-color)
    bash "$HERE/check-deps.sh" "${flags[@]}"
    exit $?
}

run_restore_kitty() {
    step "Restoring Kitty colours"
    local kitty_theme=""
    if [ -n "$RICE" ] && [ -f "$RICE/scripts/theming/app-theme.sh" ]; then
        kitty_theme="$RICE/scripts/theming/app-theme.sh"
    elif [ -f "$HERE/sekaipop/scripts/theming/app-theme.sh" ]; then
        kitty_theme="$HERE/sekaipop/scripts/theming/app-theme.sh"
    elif [ -f "$QS_DEST/scripts/theming/app-theme.sh" ]; then
        kitty_theme="$QS_DEST/scripts/theming/app-theme.sh"
    fi

    if [ -z "$kitty_theme" ]; then
        echo "The bundled app-theme helper (scripts/theming/app-theme.sh) is missing." >&2
        echo "Run --restore-kitty from a complete SekaiPop checkout or pass --rice DIR." >&2
        exit 1
    fi

    if [ "$DRY" = 1 ]; then
        info "DRY RUN: nothing will be changed."
        run sh "$kitty_theme" revert kitty
        info "would detach SekaiPop's managed block from $CFG/kitty/kitty.conf and remove $CFG/kitty/sekaipop-colors.conf"
        exit 0
    fi

    sh "$kitty_theme" revert kitty || exit $?
    ok "Kitty colour integration removed (if active)."
    info "In SekaiPop Settings -> Desktop -> App colours, keep 'kitty' off if you don't want it re-applied."
    exit 0
}

run_migration() {
    # Anything left from when SekaiPop was called pjsekai (settings, presets, app-colour blocks,
    # Hyprland overrides and backups) is moved to the new name first, respecting --hypr skip.
    local migrate=""
    if [ -f "$HERE/sekaipop/scripts/system/migrate-from-pjsekai.sh" ]; then
        migrate="$HERE/sekaipop/scripts/system/migrate-from-pjsekai.sh"
    elif [ -n "$RICE" ] && [ -f "$RICE/scripts/system/migrate-from-pjsekai.sh" ]; then
        migrate="$RICE/scripts/system/migrate-from-pjsekai.sh"
    fi
    [ -n "$migrate" ] || return 0

    local flags=()
    [ "$DRY" = 1 ] && flags+=(--dry-run)
    [ "$HYPR" = skip ] && flags+=(--skip-hypr)
    sh "$migrate" "${flags[@]}"
}

run_restore() {
    step "Restoring your previous Hyprland config"
    local last
    last=$(ls -d "$CFG"/hypr.sekaipop-backup-* 2>/dev/null | sort | tail -1 || true)
    if [ -z "$last" ]; then
        echo "No backup of your own config found (looked for $CFG/hypr.sekaipop-backup-*)." >&2
        [ -d "$CFG/hypr.sekaipop-previous" ] && echo "There is $CFG/hypr.sekaipop-previous: the sekaipop config from before the last update." >&2
        exit 1
    fi
    info "backup: $last"
    ask "Put it back as $HYPR_DEST (the current one is kept as hypr.sekaipop-replaced-$TS)?" || exit 0
    [ -e "$HYPR_DEST" ] && run mv "$HYPR_DEST" "$CFG/hypr.sekaipop-replaced-$TS"
    run cp -a "$last" "$HYPR_DEST"
    if [ "$DRY" = 0 ] && have hypridle && pgrep -x hypridle >/dev/null 2>&1; then
        pkill -x hypridle 2>/dev/null || true
        sleep 0.2
        setsid -f hypridle >/dev/null 2>&1 || true
    fi
    ok "done. Reload Hyprland (or log out and in) to use it."
    exit 0
}

# ---- Stage 0: Preconditions & environment checks --------------------------------------------
check_system() {
    step "Checking the system"
    [ "$(id -u)" = 0 ] && { echo "Run this as your normal user, not root (it calls sudo itself)." >&2; exit 1; }
    [ "$DRY" = 1 ] && info "DRY RUN: nothing will be changed."

    if [ -r /etc/os-release ]; then
        local distro
        distro=$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-unknown}")
        info "distro: $distro"
    fi
    if have pacman; then
        IS_ARCH=1
    else
        IS_ARCH=0
        warn "pacman not found: non-Arch system detected (automatic package installation will be skipped)"
    fi

    if [ "$CFG" != "$HOME/.config" ]; then
        info "XDG_CONFIG_HOME=$CFG"
    fi

    if ! resolve_rice; then
        echo "Could not find the sekaipop folder (the one with shell.qml)." >&2
        echo "Put it next to install.sh, or pass:  --rice /path/to/sekaipop" >&2
        exit 1
    fi
    [ -f "$QS_DEST/shell.qml" ] || FIRST_INSTALL=1
    VERSION=$(cat "$RICE/VERSION" 2>/dev/null || echo unknown)
    ok "rice: $RICE ${D}(version $VERSION)${Z}"

    # Hyprland config: Lua needs Hyprland 0.55+
    if have hyprctl && hypr_running; then
        HV=$(hyprctl version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)
    elif have Hyprland; then
        HV=$(Hyprland --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)
    fi
    if [ -n "$HV" ]; then ok "Hyprland $HV"; else info "Hyprland: not found / version unknown"; fi

    { [ -f "$HYPR_DEST/hyprland.lua" ] || [ -f "$HYPR_DEST/hyprland.conf" ]; } && HAVE_CFG=1
    if [ ! -d "$SRC_HYPR" ] && [ "$HYPR" != skip ] && [ "$HYPR" != merge ]; then
        echo "The preconfigured Hyprland files are missing ($SRC_HYPR)." >&2
        exit 1
    fi

    if [ "$HYPR" = auto ]; then
        HYPR=full
        if [ "$HAVE_CFG" = 1 ]; then
            if grep -qsE 'SekaiPop( \(pjsekai\))?: Hyprland configuration' "$HYPR_DEST/hyprland.lua" 2>/dev/null; then
                info "your Hyprland config is already the sekaipop one: it will be updated (your custom/ folder is kept)"
            else
                warn "you already have a Hyprland config in $HYPR_DEST."
                info "'full' replaces it with the sekaipop one (keybinds, rules, autostart). Yours is moved to"
                info "$CFG/hypr.sekaipop-backup-$TS and  ./install.sh --restore  puts it back."
                ask "Replace it? (n = keep yours and only add the small sekaipop_session file)" || HYPR=merge
            fi
        fi
    fi
    if [ "$HYPR" = full ] && [ -n "$HV" ] && ! ver_ge "$HV" 0.55; then
        warn "Hyprland $HV is older than 0.55, which is the first with the Lua config this installer writes."
        warn "Falling back to 'merge' (your hyprlang config stays; a small sekaipop_session.conf is added)."
        HYPR=merge
    fi
    info "Hyprland config mode: $HYPR"
}

# ---- Stage 1: Dependencies ------------------------------------------------------------------
install_dependencies() {
    if [ "$NODEPS" = 1 ]; then
        step "1. Dependencies"; info "skipped (--no-deps)"
        return 0
    fi
    step "1. Dependencies, fonts, services"
    if [ "$IS_ARCH" = 0 ]; then
        warn "skipping install-deps.sh (requires pacman). Install dependencies manually; run ./install.sh --check to verify."
        return 0
    fi

    local flags=()
    [ "$DRY" = 1 ] && flags+=(--dry-run)
    [ "$YES" = 1 ] && flags+=(--yes)
    [ "$HYPR" != merge ] && flags+=(--no-session)    # full/skip handle the session themselves
    SEKAIPOP_FULL_INSTALL=1 bash "$HERE/install-deps.sh" "${flags[@]}" "${DEPS_ARGS[@]}" || fail "install-deps.sh reported problems (see above)"

    if [ "$HYPR" = full ]; then
        # used by keybinds / autostart / HDMI display menu of the preconfigured config
        local extra=() p pf=()
        for p in playerctl hypridle wofi; do
            pacman -T "$p" >/dev/null 2>&1 || extra+=("$p")
        done
        if [ "${#extra[@]}" -gt 0 ]; then
            info "for the keybinds, idle lock and display menu: ${extra[*]}"
            pf=(--needed); [ "$YES" = 1 ] && pf+=(--noconfirm)
            run sudo pacman -S "${pf[@]}" "${extra[@]}" || fail "could not install ${extra[*]}"
        fi
    fi
}

# ---- Stage 2: Rice deployment & shaders -----------------------------------------------------
write_source_metadata() {
    local dest=$1
    [ -d "$HERE/.git" ] && have git && [ -d "$dest" ] || return 0
    {
        echo "commit=$(git -C "$HERE" rev-parse HEAD 2>/dev/null || echo unknown)"
        echo "repo=$(git -C "$HERE" config --get remote.origin.url 2>/dev/null || echo unknown)"
        echo "ref=$(git -C "$HERE" rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
    } > "$dest/.source" 2>/dev/null || true
}

ensure_rice_permissions() {
    local dest=$1
    [ -d "$dest/scripts" ] && find "$dest/scripts" -type f -name '*.sh' -exec chmod +x {} + 2>/dev/null || true
    [ -d "$dest/shaders" ] && find "$dest/shaders" -type f -name '*.sh' -exec chmod +x {} + 2>/dev/null || true
}

deploy_rice() {
    step "2. The rice -> $QS_DEST"
    local same_path=0
    if [ -d "$QS_DEST" ] && [ "$(realpath "$QS_DEST")" = "$RICE" ]; then
        same_path=1
        ok "the rice is already in place (installing from the same folder)"
    elif [ -d "$QS_DEST" ] && diff -rq --exclude=tests --exclude=.git --exclude=.source "$RICE" "$QS_DEST" >/dev/null 2>&1; then
        ok "the installed copy is already identical to this one"
        if [ "$DRY" = 0 ]; then
            ensure_rice_permissions "$QS_DEST"
            write_source_metadata "$QS_DEST"
        fi
    elif [ "$DRY" = 1 ]; then
        if [ -e "$QS_DEST" ]; then
            info "would back up existing $QS_DEST to $QS_DEST.bak-$TS"
        fi
        info "would stage $RICE into $(dirname "$QS_DEST") and deploy to $QS_DEST"
        info "would mark scripts/*.sh executable (tests folder $([ "$WITH_TESTS" = 1 ] && echo kept || echo left out))"
        [ -d "$HERE/.git" ] && have git && info "would write $QS_DEST/.source git metadata"
    else
        local bak="$QS_DEST.bak-$TS" had_prev=0 stage=""
        if [ -e "$QS_DEST" ]; then
            info "an existing copy is there: it is kept as $bak"
            ask "Replace it with version $VERSION?" || { echo "Stopped by you."; exit 0; }
        fi
        mkdir -p "$(dirname "$QS_DEST")" || { fail "could not create $(dirname "$QS_DEST")"; return 1; }
        stage=$(mktemp -d "$(dirname "$QS_DEST")/.sekaipop-new.XXXXXX") || { fail "could not create a temporary staging folder"; return 1; }
        register_stage "$stage"

        if ! cp -a "$RICE/." "$stage/"; then
            fail "could not copy the rice into staging"
            return 1
        fi
        rm -rf "$stage/.git"
        [ "$WITH_TESTS" = 1 ] || rm -rf "$stage/tests"
        ensure_rice_permissions "$stage"
        write_source_metadata "$stage"

        if [ -e "$QS_DEST" ]; then
            if mv "$QS_DEST" "$bak"; then
                had_prev=1
            else
                fail "could not back up the old rice"
                return 1
            fi
        fi

        if mv "$stage" "$QS_DEST"; then
            REPLACED=1
            ok "copied (tests folder $([ "$WITH_TESTS" = 1 ] && echo kept || echo left out))"
        else
            fail "could not move the staged rice into $QS_DEST"
            if [ "$had_prev" = 1 ] && [ -e "$bak" ] && [ ! -e "$QS_DEST" ]; then
                mv "$bak" "$QS_DEST" >/dev/null 2>&1 || true
            fi
            return 1
        fi
    fi

    # shaders: .qsb files are built with Qt 6.12 and older Qt cannot read them
    local qtv
    qtv=$(detect_qt_version || true)
    if [ -n "$qtv" ] && ! ver_ge "$qtv" 6.12; then
        info "Qt $qtv is older than 6.12: rebuilding the shaders once"
        local shader_script="$QS_DEST/shaders/compile-shaders.sh"
        [ "$DRY" = 1 ] && [ ! -f "$shader_script" ] && shader_script="$RICE/shaders/compile-shaders.sh"
        if [ -f "$shader_script" ]; then
            run bash "$shader_script" || fail "shader build failed (needs qt6-shadertools)"
        else
            warn "compile-shaders.sh not found; skipped shader rebuild"
        fi
    elif [ -n "$qtv" ]; then
        ok "Qt $qtv: the shipped shaders work as they are"
    else
        info "Qt version unknown: keeping shipped shaders (run shaders/compile-shaders.sh if transitions don't draw)"
    fi
    [ "$same_path" = 0 ] || true
}

# ---- Stage 3: Google Calendar sync (gcal-sync) ----------------------------------------------
setup_gcal_sync() {
    step "Google Calendar sync (gcal-sync)"
    if [ "$NO_GCAL" = 1 ]; then
        info "skipped (--no-gcal)"
        return 0
    fi

    local gcal_src="$HERE/tools/gcal-sync"
    local gcal_bin="$BIN_DIR/gcal-sync"
    local gcal_cfg="$CFG/gcal-sync"
    local gcal_units="$CFG/systemd/user"

    if [ ! -f "$gcal_src/go.mod" ]; then
        info "tools/gcal-sync not found in this checkout; skipped"
        return 0
    fi

    if [ "$DRY" = 1 ]; then
        if have go; then
            info "would build $gcal_bin from tools/gcal-sync"
        else
            warn "go not found: would skip building gcal-sync until 'go' is installed"
        fi
        if [ -d "$gcal_src/systemd" ]; then
            info "would install systemd user units into $gcal_units"
            if [ -f "$gcal_cfg/credentials.json" ] || [ -f "$gcal_cfg/url" ]; then
                info "would enable and start gcal-sync.timer (existing config detected)"
            else
                info "would leave gcal-sync.timer disabled until $gcal_cfg/credentials.json or url is configured"
            fi
        fi
        return 0
    fi

    if ! have go; then
        warn "go not found: gcal-sync was not built (install 'go', then re-run ./install.sh --no-deps)"
        return 0
    fi

    mkdir -p "$BIN_DIR"
    if (cd "$gcal_src" && CGO_ENABLED=0 go build -mod=vendor -trimpath -ldflags="-s -w" -o "$gcal_bin.tmp" .) && mv "$gcal_bin.tmp" "$gcal_bin"; then
        ok "built $gcal_bin"
    else
        rm -f "$gcal_bin.tmp"
        fail "could not build gcal-sync (go build failed)"
        return 1
    fi

    if [ -d "$gcal_src/systemd" ] && have systemctl; then
        mkdir -p "$gcal_units"
        if cp -a "$gcal_src/systemd/gcal-sync.service" "$gcal_src/systemd/gcal-sync.timer" "$gcal_units/"; then
            ok "installed gcal-sync systemd user units to $gcal_units"
        else
            fail "could not install gcal-sync systemd user units"
            return 1
        fi
        if [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] || [ -S "${XDG_RUNTIME_DIR:-/nonexistent}/bus" ]; then
            systemctl --user daemon-reload >/dev/null 2>&1 || warn "could not reload the systemd user manager"
            if [ -f "$gcal_cfg/credentials.json" ] || [ -f "$gcal_cfg/url" ]; then
                systemctl --user enable --now gcal-sync.timer >/dev/null 2>&1 \
                    && ok "gcal-sync.timer enabled (every 30 minutes)" \
                    || warn "could not enable gcal-sync.timer"
            else
                info "not enabled yet: see tools/gcal-sync/README.md, then: systemctl --user enable --now gcal-sync.timer"
            fi
        else
            info "no user D-Bus session here: enable timer after logging in with: systemctl --user enable --now gcal-sync.timer"
        fi
    fi
}

# ---- Stage 4: Kitty colour sync integration -------------------------------------------------
setup_kitty_theme() {
    step "Kitty colours"
    local kitty_theme="$RICE/scripts/theming/app-theme.sh"
    [ "$DRY" = 0 ] && [ -f "$QS_DEST/scripts/theming/app-theme.sh" ] && kitty_theme="$QS_DEST/scripts/theming/app-theme.sh"

    if [ ! -f "$kitty_theme" ]; then
        warn "app-theme.sh not found in rice; skipped Kitty colour setup"
        return 0
    fi

    local kitty_status=""
    kitty_status=$(sh "$kitty_theme" status 2>/dev/null | sed -n 's/^kitty=//p' | head -n1 || true)
    [ -n "$kitty_status" ] || kitty_status=unknown

    if [ "$KITTY" = auto ] && [ "$FIRST_INSTALL" = 1 ] && [ "$kitty_status" = off ] &&
        [ "$YES" = 0 ] && [ "$DRY" = 0 ] && [ -t 0 ]; then
        local answer=""
        read -r -p "  Enable SekaiPop's dynamic Kitty colours? [y/N] " answer
        case "$answer" in y|Y|yes|YES) KITTY=enable ;; esac
    fi

    if [ "$KITTY" = enable ]; then
        if [ "$kitty_status" = missing ] && ! have kitty && [ ! -d "$CFG/kitty" ]; then
            warn "Kitty does not appear to be installed yet ($CFG/kitty missing)."
            info "Once Kitty is installed, toggle Settings -> Desktop -> App colours -> kitty (or run: qs -c sekaipop ipc call apptheme apply kitty)."
            return 0
        fi
        if [ "$DRY" = 1 ]; then
            info "would enable Kitty colour sync (via running shell IPC 'apptheme apply kitty' when safe, or Settings -> Desktop -> App colours -> kitty)"
            return 0
        fi
        if shell_running && [ "$REPLACED" = 0 ] && have qs; then
            if qs -p "$QS_DEST" ipc call apptheme apply kitty >/dev/null 2>&1; then
                ok "Kitty colour sync enabled via running shell"
            else
                warn "could not reach running shell IPC for Kitty colours"
                info "Toggle Settings -> Desktop -> App colours -> kitty (or run: qs -c sekaipop ipc call apptheme apply kitty)."
            fi
        else
            ok "Kitty colour sync requested."
            info "SekaiPop applies Kitty colours from its active palette: once running on the new files,"
            info "toggle Settings -> Desktop -> App colours -> kitty (or run: qs -c sekaipop ipc call apptheme apply kitty)."
        fi
    else
        info "Keeping the current Kitty colour choice (status: $kitty_status)."
        case "$kitty_status" in
            on)      ok "Kitty colour sync is currently active." ;;
            off)     info "To enable later: Settings -> Desktop -> App colours -> kitty (or ./install.sh --kitty enable)." ;;
            missing) info "Kitty is not installed (no $CFG/kitty directory)." ;;
            *)       info "Inspect current app-theme status with: sh \"$kitty_theme\" status" ;;
        esac
    fi
}

# ---- Stage 5: monitors.lua & Hyprland deployment --------------------------------------------
# monitors.lua is made for THIS machine, never shipped: a file written for someone else's screens
# (a disabled laptop panel, an output that does not exist here) is what gives a black screen.
best_mode() { # best_mode <output> <WxH>  ->  prints WxH@Hz (highest Hz offered at that size), or nothing
    have hyprctl || return 1
    hyprctl monitors all 2>/dev/null | awk -v out="$1" -v res="$2" '
        /^Monitor /   { cur = $2 }
        /availableModes:/ && cur == out {
            for (i = 2; i <= NF; i++) {
                split($i, a, "@")
                if (a[1] == res) { hz = a[2]; sub(/Hz$/, "", hz); if (hz + 0 > best) { best = hz + 0; bs = hz } }
            }
        }
        END { if (bs != "") printf "%s@%s", res, bs }'
}

gen_monitors_lua() { # gen_monitors_lua <file>
    local out=$1 dir=${SEKAIPOP_DRM_DIR:-/sys/class/drm} d n st m b names=()
    for d in "$dir"/card*-*; do
        [ -e "$d/status" ] || continue
        st=$(cat "$d/status" 2>/dev/null)
        [ "$st" = connected ] || continue
        n=${d##*/}; n=${n#card*-}
        names+=("$n")
    done
    {
        printf '%s\n' '-- Made by the sekaipop installer for the screens found at install time.'
        printf '%s\n' "-- Change it in the shell's Settings > Hyprland > Displays, or with nwg-displays."
        printf '%s\n' '-- Outputs that are not listed here are set up by Hyprland itself (preferred mode, auto position).'
        if [ "${#names[@]}" -eq 0 ]; then
            printf '%s\n' '-- No connected output was found while installing, so there are no rules: Hyprland uses its defaults.'
        else
            while IFS= read -r n; do
                [ -n "$n" ] || continue
                set -- "$dir"/card*-"$n"/modes
                m=$(head -n1 "$1" 2>/dev/null | sed 's/[^0-9x].*//' || true)
                b=$(best_mode "$n" "$m" 2>/dev/null || true)
                [ -n "$b" ] && m=$b
                printf '\nhl.monitor({\n    output = "%s",\n    mode = "%s",\n    position = "auto",\n    scale = 1,\n    vrr = 0\n})\n' \
                    "$n" "${m:-preferred}"
            done < <(printf '%s\n' "${names[@]}" | sort -u)
        fi
    } > "$out"
}

restart_hypridle_if_running() {
    if have hypridle && pgrep -x hypridle >/dev/null 2>&1; then
        pkill -x hypridle 2>/dev/null || true
        sleep 0.2
        if setsid -f hypridle >/dev/null 2>&1; then
            ok "restarted hypridle with the updated hypridle.conf"
        else
            warn "could not restart hypridle: log in again for the updated idle rules"
        fi
    elif [ -f "$HYPR_DEST/hypridle.conf" ]; then
        if have hypridle; then
            info "hypridle.conf is in place (hypridle will start on next Hyprland session)"
        else
            info "hypridle.conf is in place (install 'hypridle' for automatic idle lock and suspend)"
        fi
    fi
}

deploy_hyprland() {
    step "3. Hyprland"
    local ours=0 backup_to
    grep -qsE 'SekaiPop( \(pjsekai\))?: Hyprland configuration' "$HYPR_DEST/hyprland.lua" 2>/dev/null && ours=1
    if [ "$ours" = 1 ]; then
        backup_to="$CFG/hypr.sekaipop-previous"
    else
        backup_to="$CFG/hypr.sekaipop-backup-$TS"
    fi

    case "$HYPR" in
      skip)
        info "left alone (--hypr skip). Start the shell yourself with:  qs -c sekaipop"
        ;;
      merge)
        if [ "$NODEPS" = 1 ]; then
            info "your config was kept. No session file was written because of --no-deps; add it with:"
            info "  ./install-deps.sh --no-update --core-only"
        else
            info "your config was kept; install-deps.sh added sekaipop_session.* to it (see above)"
        fi
        ;;
      full)
        if [ "$DRY" = 1 ]; then
            info "would stage the new config from $SRC_HYPR"
            [ -e "$HYPR_DEST" ] && info "would move $HYPR_DEST to $backup_to"
            info "would keep your monitors.lua, workspaces.lua, sekaipop_overrides.lua, custom/ folder, and custom extra scripts in scripts/"
            [ -f "$HYPR_DEST/monitors.lua" ] || info "would make a monitors.lua for the screens connected to this machine"
            info "would mark hypr scripts (*.sh, scripts/*.py) executable and refresh hypridle if running"
            return 0
        fi

        mkdir -p "$CFG" || { fail "could not create $CFG"; return 1; }
        local new="" f b had_prev=0
        new=$(mktemp -d "$CFG/.hypr-sekaipop-new.XXXXXX") || { fail "could not create a temporary folder in $CFG"; return 1; }
        register_stage "$new"

        if ! cp -a "$SRC_HYPR/." "$new/"; then
            fail "could not copy Hyprland config into staging"
            return 1
        fi

        for f in monitors.lua workspaces.lua sekaipop_overrides.lua; do
            [ -f "$HYPR_DEST/$f" ] && cp -a "$HYPR_DEST/$f" "$new/$f"
        done

        if [ -d "$HYPR_DEST/custom" ]; then
            mkdir -p "$new/custom"
            cp -a "$HYPR_DEST/custom/." "$new/custom/"
        fi

        # Preserve any user-added extra scripts in hypr/scripts/ without overwriting shipped ones
        if [ -d "$HYPR_DEST/scripts" ]; then
            mkdir -p "$new/scripts"
            for f in "$HYPR_DEST/scripts/"*; do
                [ -e "$f" ] || continue
                b=$(basename "$f")
                if [ ! -e "$SRC_HYPR/scripts/$b" ]; then
                    cp -a "$f" "$new/scripts/$b"
                fi
            done
        fi

        if [ ! -f "$new/monitors.lua" ]; then
            if gen_monitors_lua "$new/monitors.lua"; then
                if grep -q 'output = ' "$new/monitors.lua" 2>/dev/null; then
                    local mons
                    mons=$(grep -o 'output = "[^"]*"' "$new/monitors.lua" | cut -d'"' -f2 | paste -sd' ' -)
                    ok "monitors.lua made for the screens connected now: $mons"
                else
                    ok "monitors.lua made (no connected screens detected; Hyprland will use defaults)"
                fi
            else
                rm -f "$new/monitors.lua"
                warn "could not make monitors.lua: Hyprland will use its defaults"
            fi
        fi

        find "$new" -type f -name '*.sh' -exec chmod +x {} + 2>/dev/null || true
        [ -d "$new/scripts" ] && find "$new/scripts" -type f -name '*.py' -exec chmod +x {} + 2>/dev/null || true

        if [ -e "$HYPR_DEST" ]; then
            [ "$ours" = 1 ] && rm -rf "$backup_to"
            if mv "$HYPR_DEST" "$backup_to"; then
                had_prev=1
                info "old config kept as $backup_to"
            else
                fail "could not back up $HYPR_DEST"
                return 1
            fi
        fi

        if mv "$new" "$HYPR_DEST"; then
            ok "installed $HYPR_DEST ${D}(put your own changes in $HYPR_DEST/custom/)${Z}"
            restart_hypridle_if_running
        else
            fail "could not move the new config into place"
            if [ "$had_prev" = 1 ] && [ -e "$backup_to" ] && [ ! -e "$HYPR_DEST" ]; then
                mv "$backup_to" "$HYPR_DEST" >/dev/null 2>&1 || true
            fi
            return 1
        fi
        ;;
    esac
}

# ---- Stage 6: Verification, reload & summary ------------------------------------------------
verify_and_finish() {
    if [ -f /usr/share/wayland-sessions/hyprland.desktop ]; then
        ok "login session 'Hyprland' is installed (pick it, not the 'uwsm' one, in your login screen)"
    else
        warn "no Hyprland session file found in /usr/share/wayland-sessions: is the hyprland package installed?"
    fi

    step "Done"
    if [ "${#FAILED[@]}" -gt 0 ]; then
        printf '  %s%d problem(s):%s\n' "$R" "${#FAILED[@]}" "$Z"
        local m
        for m in "${FAILED[@]}"; do printf '    %s%s%s %s\n' "$R" "$G_BAD" "$Z" "$m"; done
    fi

    if [ "$DRY" = 0 ] && [ -f "$HERE/check-deps.sh" ]; then
        printf '\n'
        SEKAIPOP_DIR="$QS_DEST" bash "$HERE/check-deps.sh" --core || true
    fi

    # A shell that is already running keeps the old files: the folder it watches was moved
    # aside, and a reload inside the same process can fail on Qt state left from them
    # ("FaceKey is not a type", issue #79). So it is restarted as a new process.
    if [ "$DRY" = 0 ] && [ "$HYPR" = full ] && hypr_running; then
        printf '\n'
        if ask "You are inside Hyprland now. Reload it and start the shell right away?"; then
            hyprctl reload >/dev/null 2>&1 || warn "hyprctl reload returned an error"
            if [ "$REPLACED" = 1 ] && shell_running; then
                restart_shell
            elif ! shell_running; then
                if have qs; then
                    setsid -f qs -c sekaipop >/dev/null 2>&1 && ok "shell started" || warn "could not start qs -c sekaipop"
                fi
            fi
        fi
    elif [ "$DRY" = 0 ] && [ "$HYPR" = skip ] && [ "$REPLACED" = 1 ]; then
        warn "Restart SekaiPop to load the installed shell if it is already running."
    elif [ "$DRY" = 0 ] && [ "$HYPR" != skip ] && [ "$REPLACED" = 1 ] && shell_running; then
        printf '\n'
        ask "The shell is running on the old files. Restart it now?" && restart_shell
    fi

    if [ "${#FAILED[@]}" -eq 0 ]; then
        [ "$DRY" = 1 ] && result ok "Dry run finished, nothing was changed" || result ok "SekaiPop is installed"
    else
        result bad "Finished with ${#FAILED[@]} problem(s), see above"
    fi

    printf '\n  %sNext%s\n' "$B" "$Z"
    nx "If you did not reload above: log out and back in (pick the plain Hyprland session)."
    printf '      %sThe shell starts by itself. By hand:%s  %sqs -c sekaipop%s\n' "$D" "$Z" "$B" "$Z"
    nx "Keybinds: ${B}Super + /${Z} opens the cheat sheet.  ${B}Super${Z} (tap) = apps.  ${B}Super + I${Z} = settings."
    nx "Config mistakes are written to ${B}~/.cache/sekaipop/hypr-errors.log${Z} (the rest still loads)."
    nx "Undo the Hyprland part:  ${B}./install.sh --restore${Z}"
    printf '\n'
    [ "${#FAILED[@]}" -eq 0 ]
}

# ---- Entrypoint -----------------------------------------------------------------------------
main() {
    parse_args "$@"
    init_env

    [ "$CHECK" = 1 ] && run_check

    banner "SekaiPop installer" "Quickshell + Hyprland desktop"

    [ "$RESTORE_KITTY" = 1 ] && run_restore_kitty

    run_migration

    [ "$RESTORE" = 1 ] && run_restore

    check_system
    install_dependencies
    deploy_rice
    setup_gcal_sync
    setup_kitty_theme
    deploy_hyprland
    verify_and_finish
}

main "$@"
