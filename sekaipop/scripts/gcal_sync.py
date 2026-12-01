#!/usr/bin/env python3
"""
Google Calendar Sync for SekaiPop (Hyprland / Quickshell)

Syncs Google Calendar via Secret iCal (.ics) URL into
~/.local/state/sekaipop/calendarcard.json and triggers IPC reload.
"""

import argparse
import datetime
import hashlib
import json
import os
import subprocess
import sys
import time
import urllib.request

CONFIG_DIR = os.path.expanduser("~/.config/sekaipop")
URL_FILE = os.path.join(CONFIG_DIR, "gcal_url.txt")
STATE_DIR = os.path.expanduser(os.environ.get("XDG_STATE_HOME", "~/.local/state"))
CAL_STATE_FILE = os.path.join(STATE_DIR, "sekaipop", "calendarcard.json")

def unescape_ical(text):
    if not text:
        return ""
    BS = chr(92)
    text = text.replace(BS + BS, BS)
    text = text.replace(BS + "n", chr(10)).replace(BS + "N", chr(10))
    text = text.replace(BS + ",", ",")
    text = text.replace(BS + ";", ";")
    return text.strip()

def parse_ics(ics_content):
    # Unfold lines (RFC 5545 3.1)
    unfolded = ics_content.replace("\r\n ", "").replace("\r\n\t", "").replace("\n ", "").replace("\n\t", "")
    lines = unfolded.splitlines()
    
    events = []
    in_event = False
    current = {}
    
    now = datetime.datetime.now().astimezone()
    past_cutoff = (now - datetime.timedelta(days=14)).date()
    future_cutoff = (now + datetime.timedelta(days=180)).date()

    for raw_line in lines:
        line = raw_line.strip()
        if line == "BEGIN:VEVENT":
            in_event = True
            current = {}
            continue
        elif line == "END:VEVENT":
            if in_event and current.get("summary") and current.get("dtstart"):
                if current.get("status", "").upper() != "CANCELLED":
                    events.append(current)
            in_event = False
            current = {}
            continue
            
        if not in_event or not line or ":" not in line:
            continue
            
        prop, val = line.split(":", 1)
        prop_name = prop.split(";")[0].upper()
        
        if prop_name == "UID":
            current["uid"] = val.strip()
        elif prop_name == "SUMMARY":
            current["summary"] = unescape_ical(val)
        elif prop_name == "DESCRIPTION":
            current["description"] = unescape_ical(val)
        elif prop_name == "STATUS":
            current["status"] = val.strip()
        elif prop_name == "DTSTART":
            current["dtstart"] = val.strip()
            current["dtstart_prop"] = prop

    converted = []
    for ev in events:
        summary = ev.get("summary", "Event")[:80]
        note = ev.get("description", "")[:240]
        raw_dt = ev.get("dtstart", "")
        prop = ev.get("dtstart_prop", "")
        uid = ev.get("uid", summary + raw_dt)
        
        event_date = None
        event_time = ""
        
        # 1. All day date: YYYYMMDD
        if "VALUE=DATE" in prop or len(raw_dt) == 8:
            try:
                d = datetime.datetime.strptime(raw_dt[:8], "%Y%m%d").date()
                if d < past_cutoff or d > future_cutoff:
                    continue
                event_date = d.strftime("%Y-%m-%d")
                event_time = ""
            except Exception:
                continue
        # 2. DateTime: YYYYMMDDTHHMMSS[Z]
        elif "T" in raw_dt:
            try:
                if raw_dt.endswith("Z"):
                    # UTC
                    dt_utc = datetime.datetime.strptime(raw_dt[:15], "%Y%m%dT%H%M%S").replace(tzinfo=datetime.timezone.utc)
                    dt_local = dt_utc.astimezone()
                    d = dt_local.date()
                    if d < past_cutoff or d > future_cutoff:
                        continue
                    event_date = d.strftime("%Y-%m-%d")
                    event_time = dt_local.strftime("%H:%M")
                else:
                    dt = datetime.datetime.strptime(raw_dt[:15], "%Y%m%dT%H%M%S")
                    d = dt.date()
                    if d < past_cutoff or d > future_cutoff:
                        continue
                    event_date = d.strftime("%Y-%m-%d")
                    event_time = dt.strftime("%H:%M")
            except Exception:
                continue
        
        if not event_date:
            continue
            
        color_idx = int(hashlib.md5(summary.encode()).hexdigest(), 16) % 5
        ev_id = "gcal_" + hashlib.md5(uid.encode()).hexdigest()[:8]
        
        converted.append({
            "id": ev_id,
            "title": summary,
            "date": event_date,
            "time": event_time,
            "note": note,
            "color": color_idx,
            "kind": "event",
            "done": False,
            "source": "gcal"
        })
        
    return converted

def fetch_calendar(url):
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "Mozilla/5.0 (compatible; SekaiPop-GCal/1.0)"}
    )
    with urllib.request.urlopen(req, timeout=15) as resp:
        return resp.read().decode("utf-8", errors="replace")

def sync_all():
    if not os.path.exists(URL_FILE):
        print(f"[!] File URL belum ditemukan: {URL_FILE}")
        print("[i] Silakan masukkan Secret iCal URL Google Calendar Anda ke file tersebut.")
        return False
        
    urls = []
    with open(URL_FILE, "r") as f:
        for line in f:
            l = line.strip()
            if l and not l.startswith("#"):
                urls.append(l)
                
    if not urls:
        print(f"[!] Tidak ada URL valid di {URL_FILE}")
        return False
        
    all_gcal_events = []
    for u in urls:
        try:
            print(f"[*] Mengunduh kalender dari Google Calendar...")
            ics_data = fetch_calendar(u)
            parsed = parse_ics(ics_data)
            print(f"[+] Berhasil parse {len(parsed)} event.")
            all_gcal_events.extend(parsed)
        except Exception as e:
            print(f"[-] Gagal mengunduh atau parse: {e}")
            
    unique_gcal = {}
    for e in all_gcal_events:
        unique_gcal[e["id"]] = e
    gcal_list = list(unique_gcal.values())
    
    os.makedirs(os.path.dirname(CAL_STATE_FILE), exist_ok=True)
    state = {
        "x": 74,
        "y": 280,
        "scale": 1,
        "screen": "",
        "shown": True,
        "size": "full",
        "events": []
    }
    
    if os.path.exists(CAL_STATE_FILE):
        try:
            with open(CAL_STATE_FILE, "r") as f:
                data = json.load(f)
                if isinstance(data, dict):
                    state.update(data)
        except Exception as e:
            print(f"[!] Warning: gagal membaca {CAL_STATE_FILE}: {e}")
            
    kept_events = []
    for e in state.get("events", []):
        if e.get("source") != "gcal" and not str(e.get("id", "")).startswith("gcal_"):
            kept_events.append(e)
            
    merged_events = kept_events + gcal_list
    state["events"] = merged_events
    
    tmp_file = CAL_STATE_FILE + ".tmp"
    with open(tmp_file, "w") as f:
        json.dump(state, f, indent=2)
    os.replace(tmp_file, CAL_STATE_FILE)
    print(f"[+] Menyimpan {len(merged_events)} total event ({len(gcal_list)} dari Google Calendar) ke state.")
    
    try:
        subprocess.run(["qs", "-c", "sekaipop", "ipc", "call", "calendarcard", "reload"], timeout=3, check=False)
        print("[+] Quickshell calendarcard berhasil di-reload via IPC.")
    except Exception:
        pass
        
    return True

def main():
    parser = argparse.ArgumentParser(description="SekaiPop Google Calendar Sync")
    parser.add_argument("--url", help="Set URL Google Calendar (Secret iCal format)")
    parser.add_argument("--watch", type=int, default=0, help="Jalankan background loop setiap N menit")
    args = parser.parse_args()
    
    os.makedirs(CONFIG_DIR, exist_ok=True)
    if args.url:
        with open(URL_FILE, "w") as f:
            f.write(args.url.strip() + "\n")
        print(f"[+] Google Calendar iCal URL disimpan di {URL_FILE}")
        
    if args.watch > 0:
        print(f"[*] Memulai sync loop setiap {args.watch} menit...")
        while True:
            sync_all()
            time.sleep(args.watch * 60)
    else:
        sync_all()

if __name__ == "__main__":
    main()
