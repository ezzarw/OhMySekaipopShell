package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"strings"
	"time"
)

const apiBase = "https://www.googleapis.com/calendar/v3"

type apiCalendar struct {
	ID         string `json:"id"`
	Summary    string `json:"summary"`
	AccessRole string `json:"accessRole"`
}

type apiEventTime struct {
	DateTime string `json:"dateTime"`
	Date     string `json:"date"`
}

type apiEvent struct {
	ID             string       `json:"id"`
	Status         string       `json:"status"`
	Summary        string       `json:"summary"`
	Location       string       `json:"location"`
	Description    string       `json:"description"`
	Start          apiEventTime `json:"start"`
	End            apiEventTime `json:"end"`
	RecurringEvent string       `json:"recurringEventId"`
}

func apiGet(client *http.Client, token, rawURL string, out any) error {
	req, err := http.NewRequest(http.MethodGet, rawURL, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 64<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("HTTP %s: %s", resp.Status, strings.TrimSpace(string(body[:min(len(body), 300)])))
	}
	return json.Unmarshal(body, out)
}

// syncGoogleAPI lists every calendar the account can read and pulls the
// expanded events (singleEvents=true) in the window.
func syncGoogleAPI(credsPath, tokenPath string, winStart, winEnd time.Time, local *time.Location) ([]event, error) {
	tok, err := accessToken(credsPath, tokenPath)
	if err != nil {
		return nil, err
	}
	client := &http.Client{Timeout: 60 * time.Second}

	var cals []apiCalendar
	page := ""
	for {
		u := apiBase + "/users/me/calendarList?maxResults=250&minAccessRole=reader"
		if page != "" {
			u += "&pageToken=" + url.QueryEscape(page)
		}
		var res struct {
			Items         []apiCalendar `json:"items"`
			NextPageToken string        `json:"nextPageToken"`
		}
		if err := apiGet(client, tok, u, &res); err != nil {
			return nil, fmt.Errorf("calendarList: %w", err)
		}
		cals = append(cals, res.Items...)
		if res.NextPageToken == "" {
			break
		}
		page = res.NextPageToken
	}

	var out []event
	for _, cal := range cals {
		switch cal.AccessRole {
		case "owner", "writer", "reader":
		default:
			continue // freeBusyReader / none: no event details
		}
		evs, err := fetchCalendarEvents(client, tok, cal, winStart, winEnd, local)
		if err != nil {
			if !*flagQuiet {
				log.Printf("skip calendar %q: %v", cal.Summary, err)
			}
			continue
		}
		out = append(out, evs...)
	}
	return out, nil
}

func fetchCalendarEvents(client *http.Client, tok string, cal apiCalendar, winStart, winEnd time.Time, local *time.Location) ([]event, error) {
	var out []event
	page := ""
	for {
		q := url.Values{}
		q.Set("timeMin", winStart.Format(layoutRFC3339))
		q.Set("timeMax", winEnd.Format(layoutRFC3339))
		q.Set("singleEvents", "true")
		q.Set("orderBy", "startTime")
		q.Set("maxResults", "2500")
		if page != "" {
			q.Set("pageToken", page)
		}
		u := apiBase + "/calendars/" + url.PathEscape(cal.ID) + "/events?" + q.Encode()
		var res struct {
			Items         []apiEvent `json:"items"`
			NextPageToken string     `json:"nextPageToken"`
		}
		if err := apiGet(client, tok, u, &res); err != nil {
			return nil, err
		}
		for _, ev := range res.Items {
			if ev.Status == "cancelled" {
				continue
			}
			out = append(out, apiEventToCard(cal, ev, local)...)
		}
		if res.NextPageToken == "" {
			break
		}
		page = res.NextPageToken
	}
	return out, nil
}

func apiEventToCard(cal apiCalendar, ev apiEvent, local *time.Location) []event {
	var start, end time.Time
	allDay := false
	if ev.Start.DateTime != "" {
		t, err := time.Parse(layoutRFC3339, ev.Start.DateTime)
		if err != nil {
			return nil
		}
		start = t
		if ev.End.DateTime != "" {
			if e, err := time.Parse(layoutRFC3339, ev.End.DateTime); err == nil {
				end = e
			}
		}
		if end.IsZero() || !end.After(start) {
			end = start.Add(time.Hour)
		}
	} else if ev.Start.Date != "" {
		allDay = true
		t, err := time.ParseInLocation(layoutDate, ev.Start.Date, local)
		if err != nil {
			return nil
		}
		start = t
		if ev.End.Date != "" {
			if e, err := time.ParseInLocation(layoutDate, ev.End.Date, local); err == nil {
				end = e
			}
		}
		if end.IsZero() || !end.After(start) {
			end = start.AddDate(0, 0, 1)
		}
	} else {
		return nil
	}

	s := start.In(local)
	e := end.In(local)
	startDay := time.Date(s.Year(), s.Month(), s.Day(), 0, 0, 0, 0, local)
	lastDay := time.Date(e.Year(), e.Month(), e.Day(), 0, 0, 0, 0, local)
	if allDay {
		lastDay = lastDay.AddDate(0, 0, -1)
	}
	if lastDay.Before(startDay) {
		lastDay = startDay
	}
	if span := daysBetween(startDay, lastDay); span > maxSpan {
		lastDay = startDay.AddDate(0, 0, maxSpan-1)
	}

	uidKey := cal.ID + "|" + ev.ID
	title := truncate(collapse(ev.Summary), maxTitle)
	if title == "" {
		title = "(no title)"
	}
	note := makeNote(ev.Location, ev.Description)
	color := colorFor(uidKey)

	var out []event
	for d := startDay; !d.After(lastDay); d = d.AddDate(0, 0, 1) {
		evCard := event{
			ID:    makeID(uidKey, start, allDay, d),
			Title: title,
			Date:  d.Format(strings.Join([]string{"2006", "01", "02"}, "-")),
			Time:  "",
			Note:  note,
			Color: color,
			Kind:  "event",
		}
		if !allDay && d.Equal(startDay) {
			evCard.Time = s.Format("15:04")
		}
		out = append(out, evCard)
	}
	return out
}
