#!/bin/bash

# Low-battery alert & auto-suspend watcher.
# - <= 20% and not charging: critical alert (once per discharge cycle)
# - <= 2%  and not charging: critical alert + suspend (60s cooldown on wake)

LOCK_FILE="${XDG_RUNTIME_DIR:-/tmp}/battery-alert.lock"
POLL_SECONDS=15
WARN_LEVEL=20
SLEEP_LEVEL=2
SLEEP_COOLDOWN=60

exec 9>"$LOCK_FILE"
flock -n 9 || exit 0

find_battery() {
    local d
    for d in /sys/class/power_supply/BAT*; do
        if [[ -r "$d/capacity" && -r "$d/status" ]]; then
            printf '%s\n' "$d"
            return 0
        fi
    done
    return 1
}

is_ac_online() {
    local d t
    for d in /sys/class/power_supply/*; do
        [[ -r "$d/type" && -r "$d/online" ]] || continue
        t=$(<"$d/type")
        if [[ "$t" == "Mains" && "$(<"$d/online")" == "1" ]]; then
            return 0
        fi
    done
    return 1
}

is_discharging() {
    local bat="$1" status
    status=$(<"$bat/status")
    [[ "$status" == "Discharging" ]] && ! is_ac_online
}

notify_low() {
    local cap="$1"
    command -v notify-send >/dev/null 2>&1 || return 0
    notify-send -u critical -a sekaipop -i battery-low \
        "Baterai lemah (${cap}%)" \
        "Segera colokkan charger. Laptop akan otomatis sleep di ${SLEEP_LEVEL}%."
}

notify_sleep() {
    local cap="$1"
    command -v notify-send >/dev/null 2>&1 || return 0
    notify-send -u critical -a sekaipop -i battery-caution \
        "Baterai kritis (${cap}%)" \
        "Belum dicas — laptop otomatis sleep sekarang."
}

alerted_20=0
last_sleep_ts=0

while true; do
    bat=$(find_battery) || { sleep 60; continue; }
    cap=$(<"$bat/capacity")

    if ! is_discharging "$bat"; then
        alerted_20=0
        last_sleep_ts=0
        sleep "$POLL_SECONDS"
        continue
    fi

    if (( cap <= WARN_LEVEL && alerted_20 == 0 )); then
        notify_low "$cap"
        alerted_20=1
    fi

    if (( cap <= SLEEP_LEVEL )); then
        now=$(date +%s)
        if (( now - last_sleep_ts >= SLEEP_COOLDOWN )); then
            notify_sleep "$cap"
            sleep 2
            if is_discharging "$bat"; then
                last_sleep_ts=$(date +%s)
                systemctl suspend || loginctl suspend
            else
                alerted_20=0
                last_sleep_ts=0
            fi
        fi
    fi

    sleep "$POLL_SECONDS"
done
