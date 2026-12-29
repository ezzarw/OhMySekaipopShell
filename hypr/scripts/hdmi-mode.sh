#!/usr/bin/env bash
# Mode output HDMI (default: HDMI-A-2, port di GPU NVIDIA).
#
#   present  -> mirror layar laptop (mode presentasi, seperti "Duplicate" di Windows)
#   extend   -> monitor kedua (extend ke kanan)
#   off      -> matikan output HDMI
#
# Tanpa argumen = buka menu (dipanggil dari Super+P).
# Pilihan disimpan ke monitors.lua supaya tetap dipakai saat kabel dicabut/colok lagi.
set -uo pipefail

OUT="HDMI-A-2"
MON="$HOME/.config/hypr/monitors.lua"
STATUS="/sys/class/drm/card0-${OUT}/status"

connected() { [[ "$(cat "$STATUS" 2>/dev/null)" == "connected" ]]; }

notify() {
    command -v notify-send >/dev/null 2>&1 && notify-send -a "Display" "$1" "$2" 2>/dev/null
    return 0
}

eval_lua() {
    hyprctl eval "$1" >/dev/null 2>&1 || hyprctl reload >/dev/null 2>&1
}

write_monitors() {
    local mode="$1" stanza
    case "$mode" in
        present)
            stanza='hl.monitor({
    output = "HDMI-A-2",
    mode = "1920x1080@60.00",
    position = "auto",
    scale = 1,
    mirror = "eDP-1"
})'
            ;;
        extend)
            stanza='hl.monitor({
    output = "HDMI-A-2",
    mode = "1920x1080@60.00",
    position = "auto",
    scale = 1
})'
            ;;
        off)
            stanza='hl.monitor({
    output = "HDMI-A-2",
    disabled = true
})'
            ;;
    esac

    cat > "$MON" <<EOF
-- Made by the sekaipop installer for the screens found at install time.
-- Change it in the shell's Settings > Hyprland > Displays, or with nwg-displays.
-- Outputs that are not listed here are set up by Hyprland itself (preferred mode, auto position).

hl.monitor({
    output = "eDP-1",
    mode = "1920x1080@144.00",
    position = "auto",
    scale = 1,
    vrr = 0
})

-- HDMI: ditulis oleh scripts/hdmi-mode.sh (Super+P). Jangan edit manual,
-- nanti ketimpa lagi saat ganti mode.
-- present = mirror layar laptop, extend = monitor kedua, off = nonaktif.
${stanza}
EOF
}

apply_mode() {
    local mode="$1"
    case "$mode" in
        present)
            eval_lua 'hl.monitor({ output = "HDMI-A-2", mode = "1920x1080@60.00", position = "auto", scale = 1, mirror = "eDP-1" })'
            write_monitors present
            notify "HDMI: Presentasi" "Mirror layar laptop (1920x1080@60)"
            ;;
        extend)
            eval_lua 'hl.monitor({ output = "HDMI-A-2", mode = "1920x1080@60.00", position = "auto", scale = 1 })'
            write_monitors extend
            notify "HDMI: Monitor kedua" "Extend ke kanan (1920x1080@60)"
            ;;
        off)
            eval_lua 'hl.monitor({ output = "HDMI-A-2", disabled = true })'
            write_monitors off
            notify "HDMI: Dimatikan" "Output HDMI nonaktif"
            ;;
        *)
            echo "usage: $0 [present|extend|off]" >&2
            exit 2
            ;;
    esac
    connected || notify "Catatan" "TV belum tersambung; mode disimpan dan dipakai saat kabel dicolok."
}

menu() {
    local choice=""
    local opts=$'Presentasi  ·  mirror layar laptop\nMonitor kedua  ·  extend ke kanan\nMatikan HDMI'

    if command -v wofi >/dev/null 2>&1; then
        choice=$(printf '%s\n' "$opts" | wofi --dmenu --prompt "Mode HDMI" --width 380 --height 200 --cache-file /dev/null 2>/dev/null)
    elif command -v fuzzel >/dev/null 2>&1; then
        choice=$(printf '%s\n' "$opts" | fuzzel --dmenu --prompt "Mode HDMI: " --width 40 --lines 3 2>/dev/null)
    elif command -v rofi >/dev/null 2>&1; then
        choice=$(printf '%s\n' "$opts" | rofi -dmenu -p "Mode HDMI" 2>/dev/null)
    elif command -v zenity >/dev/null 2>&1; then
        choice=$(zenity --list --title="Mode HDMI" --column="Mode" \
            "Presentasi  ·  mirror layar laptop" \
            "Monitor kedua  ·  extend ke kanan" \
            "Matikan HDMI" 2>/dev/null)
    else
        notify "Mode HDMI" "Install wofi/fuzzel/rofi/zenity atau jalankan: hdmi-mode.sh present|extend|off"
        return 1
    fi

    case "${choice:-}" in
        Presentasi*) apply_mode present ;;
        Monitor*)    apply_mode extend ;;
        Matikan*)    apply_mode off ;;
    esac
}

if [[ $# -ge 1 ]]; then
    apply_mode "$1"
else
    menu
fi
