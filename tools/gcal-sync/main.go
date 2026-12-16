// gcal-sync pulls one or more Google Calendar "Secret address in iCal format"
// feeds and mirrors the next N days of events into the SekaiPop Quickshell
// desktop calendar card (calendarcard.json), then asks the shell to reload it.
//
// Synced events have ids prefixed with "gcal:" and are replaced on every run;
// every other event in the card is left untouched.
package main

import (
	"bytes"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"hash/fnv"
	"io"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"
	_ "time/tzdata"

	ics "github.com/arran4/golang-ical"
	rrule "github.com/teambition/rrule-go"
)

const (
	idPrefix  = "gcal:"
	maxEvents = 1000
	maxTitle  = 80
	maxNote   = 240
	maxSpan   = 31 // days a single multi-day event may cover
)

var (
	flagConfig = flag.String("config", defaultConfig(), "file with the calendar iCal URL(s), one per line")
	flagState  = flag.String("state", defaultState(), "SekaiPop calendarcard.json path")
	flagDays   = flag.Int("days", 60, "how many days ahead to include")
	flagFile   = flag.String("file", "", "read a local .ics file instead of fetching the URL(s) (testing)")
	flagDryRun = flag.Bool("dry-run", false, "print the resulting state to stdout instead of writing it")
	flagReload = flag.Bool("reload", true, "run `qs -c sekaipop ipc call calendarcard reload` after saving")
	flagQuiet  = flag.Bool("q", false, "only log errors")
	flagOnce   = flag.Bool("once", false, "run a single sync and exit (default when not a timer)")
	flagCreds  = flag.String("creds", defaultCreds(), "Google OAuth client JSON (Desktop app); enables API mode when present")
	flagToken  = flag.String("token", defaultToken(), "where the OAuth token is stored")
	flagAuth   = flag.Bool("auth", false, "run Google OAuth login, save the token, then exit")
)

func main() {
	flag.Parse()
	log.SetFlags(log.LstdFlags)
	log.SetPrefix("gcal-sync: ")
	if *flagAuth {
		if err := authFlow(*flagCreds, *flagToken); err != nil {
			fatal(err)
		}
		return
	}

	now := time.Now()
	loc := now.Location()
	dayStart := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, loc)
	winStart := dayStart
	winEnd := dayStart.AddDate(0, 0, *flagDays+1) // exclusive

	events := make([]event, 0, 64)
	seen := map[string]bool{}
	addEvents := func(evs []event) {
		for _, e := range evs {
			if seen[e.ID] {
				continue
			}
			seen[e.ID] = true
			events = append(events, e)
		}
	}

	if *flagFile != "" {
		b, err := os.ReadFile(*flagFile)
		if err != nil {
			fatal(err)
		}
		evs, err := parseCalendar(b, winStart, winEnd, loc)
		if err != nil {
			fatal(err)
		}
		addEvents(evs)
	} else if _, err := os.Stat(*flagCreds); err == nil {
		evs, err := syncGoogleAPI(*flagCreds, *flagToken, winStart, winEnd, loc)
		if err != nil {
			fatal(err)
		}
		addEvents(evs)
	} else {
		urls, err := readURLs(*flagConfig)
		if err != nil {
			fatal(err)
		}
		client := &http.Client{Timeout: 30 * time.Second}
		for _, u := range urls {
			b, err := fetch(client, u)
			if err != nil {
				fatal(fmt.Errorf("fetch %s: %w", redact(u), err))
			}
			evs, err := parseCalendar(b, winStart, winEnd, loc)
			if err != nil {
				fatal(err)
			}
			addEvents(evs)
		}
	}
	sort.SliceStable(events, func(i, j int) bool {
		if events[i].Date != events[j].Date {
			return events[i].Date < events[j].Date
		}
		if events[i].Time != events[j].Time {
			return events[i].Time < events[j].Time
		}
		return events[i].Title < events[j].Title
	})

	out, count, err := mergeState(*flagState, events)
	if err != nil {
		fatal(err)
	}
	if *flagDryRun {
		if _, err := os.Stdout.Write(out); err != nil {
			fatal(err)
		}
		return
	}
	if err := writeAtomic(*flagState, out); err != nil {
		fatal(err)
	}
	if !*flagQuiet {
		log.Printf("synced %d events (%d total in card) -> %s", count, totalEvents(out), *flagState)
	}
	if *flagReload {
		reloadShell()
	}
}

func fatal(err error) {
	log.Println(err)
	os.Exit(1)
}

func defaultConfig() string {
	if d, err := os.UserConfigDir(); err == nil {
		return filepath.Join(d, "gcal-sync", "url")
	}
	return filepath.Join(os.Getenv("HOME"), ".config", "gcal-sync", "url")
}

func defaultState() string {
	dir := os.Getenv("XDG_STATE_HOME")
	if dir == "" {
		dir = filepath.Join(os.Getenv("HOME"), ".local", "state")
	}
	return filepath.Join(dir, "sekaipop", "calendarcard.json")
}

func readURLs(path string) ([]string, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var urls []string
	for _, line := range strings.Split(string(b), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		urls = append(urls, line)
	}
	if len(urls) == 0 {
		return nil, fmt.Errorf("no calendar URL in %s", path)
	}
	return urls, nil
}

func fetch(client *http.Client, url string) ([]byte, error) {
	req, err := http.NewRequest(http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "gcal-sync/1.0")
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %s", resp.Status)
	}
	return io.ReadAll(io.LimitReader(resp.Body, 32<<20))
}

func redact(u string) string {
	if i := strings.Index(u, "?"); i >= 0 {
		return u[:i] + "?…"
	}
	return u
}

// event is the shape CalendarCardService / EventMath.js expects.
type event struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	Date  string `json:"date"`
	Time  string `json:"time"`
	Note  string `json:"note"`
	Color int    `json:"color"`
	Kind  string `json:"kind"`
	Done  bool   `json:"done"`
}

func parseCalendar(data []byte, winStart, winEnd time.Time, local *time.Location) ([]event, error) {
	cal, err := ics.ParseCalendar(bytes.NewReader(data))
	if err != nil {
		return nil, fmt.Errorf("parse calendar: %w", err)
	}

	type raw struct {
		ev       *ics.VEvent
		uid      string
		start    time.Time
		end      time.Time
		allDay   bool
		summary  string
		location string
		desc     string
		rrule    string
		exdates  []time.Time
		recID    *time.Time
		status   string
	}
	var raws []*raw
	overrides := map[string]map[time.Time]bool{} // uid -> recurrence-ids that have their own VEVENT

	for _, ev := range cal.Events() {
		r := &raw{ev: ev}
		for i := range ev.Properties {
			p := &ev.Properties[i]
			switch strings.ToUpper(p.IANAToken) {
			case "UID":
				r.uid = strings.TrimSpace(p.Value)
			case "SUMMARY":
				r.summary = p.Value
			case "LOCATION":
				r.location = p.Value
			case "DESCRIPTION":
				r.desc = p.Value
			case "RRULE":
				r.rrule = strings.TrimSpace(p.Value)
			case "EXDATE":
				for _, chunk := range strings.Split(p.Value, ",") {
					if t, ok := parseDTValue(strings.TrimSpace(chunk), p.ICalParameters, local); ok {
						r.exdates = append(r.exdates, t)
					}
				}
			case "RECURRENCE-ID":
				if t, ok := parseDTValue(strings.TrimSpace(p.Value), p.ICalParameters, local); ok {
					tt := t
					r.recID = &tt
				}
			case "STATUS":
				r.status = strings.ToUpper(strings.TrimSpace(p.Value))
			case "DTSTART":
				if t, allDay, ok := parseDTProp(p, local); ok {
					r.start = t
					r.allDay = allDay
				} else {
					r.start = time.Time{}
				}
			case "DTEND":
				if t, _, ok := parseDTProp(p, local); ok {
					r.end = t
				}
			case "DURATION":
				if d, ok := parseDuration(p.Value); ok {
					r.end = r.start.Add(d)
				}
			}
		}
		if r.start.IsZero() {
			continue
		}
		if r.end.IsZero() || !r.end.After(r.start) {
			if r.allDay {
				r.end = r.start.AddDate(0, 0, 1)
			} else {
				r.end = r.start.Add(time.Hour)
			}
		}
		if r.status == "CANCELLED" && r.recID == nil {
			continue
		}
		if r.uid == "" {
			h := sha1.Sum([]byte(r.summary + "|" + r.start.UTC().Format("20060102T150405Z")))
			r.uid = hex.EncodeToString(h[:8])
		}
		if r.recID != nil {
			if overrides[r.uid] == nil {
				overrides[r.uid] = map[time.Time]bool{}
			}
			overrides[r.uid][r.recID.UTC()] = true
		}
		raws = append(raws, r)
	}

	var out []event
	add := func(r *raw, occStart, occEnd time.Time, allDay bool) {
		// Working in local days.
		s := occStart.In(local)
		e := occEnd.In(local)
		startDay := time.Date(s.Year(), s.Month(), s.Day(), 0, 0, 0, 0, local)
		lastDay := time.Date(e.Year(), e.Month(), e.Day(), 0, 0, 0, 0, local)
		if !allDay && !e.After(s) {
			lastDay = startDay
		}
		if allDay {
			// DTEND is exclusive for all-day events.
			lastDay = lastDay.AddDate(0, 0, -1)
			if lastDay.Before(startDay) {
				lastDay = startDay
			}
		}
		// Clip to window.
		if !lastDay.Before(winStart) && startDay.Before(winEnd) {
			first := startDay
			if first.Before(winStart) {
				first = winStart
			}
			last := lastDay
			if !last.Before(winEnd) {
				last = winEnd.AddDate(0, 0, -1)
			}
			if span := daysBetween(startDay, lastDay); span > maxSpan {
				lastDay = startDay.AddDate(0, 0, maxSpan-1)
				last = lastDay
			}
			for d := first; !d.After(last); d = d.AddDate(0, 0, 1) {
				ev := event{
					ID:    makeID(r.uid, occStart, allDay, d),
					Title: truncate(collapse(r.summary), maxTitle),
					Date:  d.Format(strings.Join([]string{"2006", "01", "02"}, "-")),
					Time:  "",
					Note:  makeNote(r.location, r.desc),
					Color: colorFor(r.uid),
					Kind:  "event",
				}
				if ev.Title == "" {
					ev.Title = "(no title)"
				}
				if !allDay && d.Equal(startDay) {
					ev.Time = s.Format("15:04")
				}
				out = append(out, ev)
			}
		}
	}

	for _, r := range raws {
		if r.status == "CANCELLED" {
			continue
		}
		if r.rrule == "" {
			if overlaps(r.start, r.end, winStart, winEnd) {
				add(r, r.start, r.end, r.allDay)
			}
			continue
		}
		// Recurring event: expand with RRULE from DTSTART, skip EXDATE and overridden instances.
		rule := strings.TrimSpace(r.rrule)
		rule = strings.TrimPrefix(rule, "RRULE:")
		rr, err := rrule.StrToRRule(rule)
		if err != nil {
			if !*flagQuiet {
				log.Printf("skip bad RRULE %q: %v", r.rrule, err)
			}
			continue
		}
		rr.DTStart(r.start)
		occ := rr.Between(winStart, winEnd, true)
		ex := map[time.Time]bool{}
		for _, x := range r.exdates {
			ex[x.UTC()] = true
		}
		dur := r.end.Sub(r.start)
		if r.allDay {
			dur = 24 * time.Hour * time.Duration(daysBetween(r.start, r.end))
			if dur <= 0 {
				dur = 24 * time.Hour
			}
		}
		for _, t := range occ {
			if ex[t.UTC()] {
				continue
			}
			if overrides[r.uid][t.UTC()] {
				continue
			}
			occStart := t
			occEnd := t.Add(dur)
			if overlaps(occStart, occEnd, winStart, winEnd) {
				add(r, occStart, occEnd, r.allDay)
			}
		}
	}
	return out, nil
}

func overlaps(start, end, winStart, winEnd time.Time) bool {
	if end.Before(start) {
		end = start
	}
	return start.Before(winEnd) && !end.Before(winStart)
}

func daysBetween(a, b time.Time) int {
	da := time.Date(a.Year(), a.Month(), a.Day(), 0, 0, 0, 0, time.UTC)
	db := time.Date(b.Year(), b.Month(), b.Day(), 0, 0, 0, 0, time.UTC)
	return int(db.Sub(da).Hours() / 24)
}

func makeID(uid string, start time.Time, allDay bool, day time.Time) string {
	u := sanitizeID(uid)
	if len(u) > 64 {
		h := sha1.Sum([]byte(uid))
		u = hex.EncodeToString(h[:8])
	}
	suffix := start.UTC().Format("20060102T150405Z")
	if allDay {
		suffix = start.Format("20060102")
	}
	return idPrefix + u + "@" + suffix + ":" + day.Format("20060102")
}

func sanitizeID(s string) string {
	var b strings.Builder
	for _, r := range s {
		if r == ' ' || r == '\t' || r == '\n' || r == ':' || r == '@' || r == '/' || r == '\\' {
			b.WriteByte('_')
		} else {
			b.WriteRune(r)
		}
	}
	return b.String()
}

func parseDTProp(p *ics.IANAProperty, local *time.Location) (time.Time, bool, bool) {
	return parseDT(strings.TrimSpace(p.Value), p.ICalParameters, local)
}

// parseDTValue returns just the time, ignoring the all-day flag.
func parseDTValue(v string, _ map[string][]string, local *time.Location) (time.Time, bool) {
	t, _, ok := parseDT(v, nil, local)
	return t, ok
}

func parseDT(v string, params map[string][]string, local *time.Location) (time.Time, bool, bool) {
	v = strings.TrimSpace(v)
	if v == "" {
		return time.Time{}, false, false
	}
	loc := local
	if tz := firstParam(params, "TZID"); tz != "" {
		if l, err := time.LoadLocation(strings.Trim(tz, `"`)); err == nil {
			loc = l
		}
	}
	if len(v) == 8 && isDigits(v) {
		t, err := time.ParseInLocation("20060102", v, loc)
		return t, true, err == nil
	}
	if strings.HasSuffix(v, "Z") {
		t, err := time.ParseInLocation("20060102T150405Z", v, time.UTC)
		return t, false, err == nil
	}
	t, err := time.ParseInLocation("20060102T150405", v, loc)
	return t, false, err == nil
}

func firstParam(params map[string][]string, key string) string {
	for k, v := range params {
		if strings.EqualFold(k, key) && len(v) > 0 {
			return v[0]
		}
	}
	return ""
}

func isDigits(s string) bool {
	for _, r := range s {
		if r < '0' || r > '9' {
			return false
		}
	}
	return true
}

func parseDuration(v string) (time.Duration, bool) {
	v = strings.TrimSpace(strings.ToUpper(v))
	// e.g. P1D, PT1H30M, P1DT2H, -PT15M, P1W
	neg := false
	if strings.HasPrefix(v, "-") {
		neg = true
		v = v[1:]
	} else if strings.HasPrefix(v, "+") {
		v = v[1:]
	}
	if !strings.HasPrefix(v, "P") {
		return 0, false
	}
	v = v[1:]
	var d time.Duration
	inTime := false
	num := 0
	hasNum := false
	got := false
	for _, r := range v {
		if r == 'T' {
			inTime = true
			continue
		}
		if r >= '0' && r <= '9' {
			num = num*10 + int(r-'0')
			hasNum = true
			continue
		}
		if !hasNum {
			return 0, false
		}
		switch r {
		case 'W':
			d += time.Duration(num) * 7 * 24 * time.Hour
		case 'D':
			if inTime {
				return 0, false
			}
			d += time.Duration(num) * 24 * time.Hour
		case 'H':
			if !inTime {
				return 0, false
			}
			d += time.Duration(num) * time.Hour
		case 'M':
			if !inTime {
				return 0, false
			}
			d += time.Duration(num) * time.Minute
		case 'S':
			if !inTime {
				return 0, false
			}
			d += time.Duration(num) * time.Second
		default:
			return 0, false
		}
		num = 0
		hasNum = false
		got = true
	}
	if !got || hasNum {
		return 0, false
	}
	if neg {
		d = -d
	}
	return d, true
}

func collapse(s string) string {
	// Google escapes \n \, \; in text values.
	s = strings.ReplaceAll(s, `\n`, " ")
	s = strings.ReplaceAll(s, `\N`, " ")
	s = strings.ReplaceAll(s, `\,`, ",")
	s = strings.ReplaceAll(s, `\;`, ";")
	s = strings.ReplaceAll(s, `\\`, `\`)
	return strings.Join(strings.Fields(s), " ")
}

func truncate(s string, max int) string {
	r := []rune(s)
	if len(r) <= max {
		return s
	}
	return strings.TrimSpace(string(r[:max]))
}

func makeNote(location, desc string) string {
	loc := collapse(location)
	d := collapse(desc)
	note := d
	if loc != "" {
		if note != "" {
			note = loc + " — " + note
		} else {
			note = loc
		}
	}
	return truncate(note, maxNote)
}

func colorFor(uid string) int {
	h := fnv.New32a()
	h.Write([]byte(uid))
	return int(h.Sum32() % 5)
}

// mergeState keeps every field of the existing state file, drops old gcal:
// events, appends the new ones, and returns the encoded JSON.
func mergeState(path string, fresh []event) ([]byte, int, error) {
	st := map[string]any{}
	b, err := os.ReadFile(path)
	if err == nil && len(bytes.TrimSpace(b)) > 0 {
		dec := json.NewDecoder(bytes.NewReader(b))
		dec.UseNumber()
		if err := dec.Decode(&st); err != nil {
			return nil, 0, fmt.Errorf("parse %s: %w", path, err)
		}
		if st == nil {
			st = map[string]any{}
		}
	} else if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, 0, err
	}

	kept := make([]any, 0, len(fresh)+8)
	existing, _ := st["events"].([]any)
	for _, raw := range existing {
		m, ok := raw.(map[string]any)
		if !ok {
			continue
		}
		id, _ := m["id"].(string)
		if strings.HasPrefix(id, idPrefix) {
			continue
		}
		kept = append(kept, m)
	}

	room := maxEvents - len(kept)
	if room < 0 {
		room = 0
	}
	added := fresh
	if len(added) > room {
		added = added[:room]
	}
	for _, e := range added {
		kept = append(kept, map[string]any{
			"id":    e.ID,
			"title": e.Title,
			"date":  e.Date,
			"time":  e.Time,
			"note":  e.Note,
			"color": e.Color,
			"kind":  e.Kind,
			"done":  e.Done,
		})
	}
	st["events"] = kept

	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(st); err != nil {
		return nil, 0, err
	}
	return buf.Bytes(), len(added), nil
}

func totalEvents(data []byte) int {
	var st struct {
		Events []json.RawMessage `json:"events"`
	}
	_ = json.Unmarshal(data, &st)
	return len(st.Events)
}

func writeAtomic(path string, data []byte) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".calendarcard-*.tmp")
	if err != nil {
		return err
	}
	name := tmp.Name()
	defer os.Remove(name)
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := os.Chmod(name, 0o644); err != nil {
		return err
	}
	return os.Rename(name, path)
}

func reloadShell() {
	exe, err := exec.LookPath("qs")
	if err != nil {
		if _, statErr := os.Stat("/usr/bin/qs"); statErr != nil {
			return
		}
		exe = "/usr/bin/qs"
	}
	cmd := exec.Command(exe, "-c", "sekaipop", "ipc", "call", "calendarcard", "reload")
	done := make(chan error, 1)
	go func() {
		cmd.Stdout = nil
		cmd.Stderr = nil
		done <- cmd.Run()
	}()
	select {
	case err := <-done:
		if err != nil && !*flagQuiet {
			log.Printf("shell reload failed (is SekaiPop running?): %v", err)
		}
	case <-time.After(5 * time.Second):
		_ = cmd.Process.Kill()
		if !*flagQuiet {
			log.Printf("shell reload timed out")
		}
	}
}
