# gcal-sync

Read-only Google Calendar sync for the SekaiPop desktop calendar card.

It mirrors the next 60 days of events into
`${XDG_STATE_HOME:-~/.local/state}/sekaipop/calendarcard.json` and asks the shell
to reload the card (`qs -c sekaipop ipc call calendarcard reload`). Synced events
have ids starting with `gcal:` and are replaced on every run; events you add by
hand on the card are kept untouched.

The installer builds `~/.local/bin/gcal-sync` and copies the systemd user units.

## Modes

- **OAuth + Google Calendar API** (recommended). Works with every calendar you
  can read, including shared/subscribed calendars such as a university or team
  calendar. Recurring events are expanded by Google (`singleEvents=true`).
  Enabled automatically when `~/.config/gcal-sync/credentials.json` exists.
- **Secret/public iCal URL** (fallback). Enabled when there is no
  `credentials.json`; reads the URLs in `~/.config/gcal-sync/url` (one per
  line, `#` comments allowed). Does not work for calendars that are private and
  not owned by you.

## Build

```bash
cd tools/gcal-sync
CGO_ENABLED=0 go build -mod=vendor -trimpath -ldflags="-s -w" -o ~/.local/bin/gcal-sync .
```

Dependencies are vendored, so the build needs no network access.

## OAuth setup (once)

1. Create a project in the [Google Cloud Console](https://console.cloud.google.com/).
2. **APIs & Services → Library** → enable **Google Calendar API**.
3. **Google Auth Platform** (or *APIs & Services → OAuth consent screen*):
   - **Branding**: app name, user support email, developer contact email. Also
     add an application home page and privacy policy URL if you want to publish.
   - **Audience**: User type **External**; add your own Google account under
     **Test users**.
   - After the first successful login, click **Publish app** (status *In
     production*) so the refresh token does not expire after 7 days.
4. **Clients → Create client** → application type **Desktop app** → download
   the JSON and save it as `~/.config/gcal-sync/credentials.json` (`chmod 600`).
5. Log in once:

   ```bash
   ~/.local/bin/gcal-sync -auth
   ```

   A browser opens; approve access. The token is stored at
   `~/.config/gcal-sync/token.json` (`chmod 600`) and refreshed automatically.
6. Sync and enable the timer:

   ```bash
   ~/.local/bin/gcal-sync
   systemctl --user daemon-reload
   systemctl --user enable --now gcal-sync.timer
   ```

### iCal fallback

Save one or more iCal URLs to `~/.config/gcal-sync/url` (`chmod 600`), for
example the *Secret address in iCal format* from Google Calendar settings, then
run `~/.local/bin/gcal-sync` and enable the timer as above. If
`credentials.json` is present, API mode takes precedence.

## Files

Everything private lives in `~/.config/gcal-sync/` and is never read from the
repository:

| File | Purpose |
|---|---|
| `credentials.json` | Google OAuth client (Desktop app) |
| `token.json` | OAuth access + refresh token, written by `-auth` |
| `url` | iCal fallback URLs |

These files, plus local binaries, are git-ignored.

## Flags

| Flag | Default | Purpose |
|---|---|---|
| `-auth` | | Run the OAuth login flow, save `token.json`, exit |
| `-days N` | `60` | How many days ahead to include |
| `-state PATH` | SekaiPop `calendarcard.json` | State file to merge into |
| `-creds PATH` | `~/.config/gcal-sync/credentials.json` | OAuth client JSON |
| `-token PATH` | `~/.config/gcal-sync/token.json` | OAuth token JSON |
| `-config PATH` | `~/.config/gcal-sync/url` | iCal URL list (fallback mode) |
| `-file PATH` | | Parse a local `.ics` file instead (testing) |
| `-dry-run` | | Print the resulting state JSON, write nothing |
| `-reload=false` | reload on | Skip the shell IPC reload |
| `-q` | | Only log errors |

## Privacy

The tool requests only
`https://www.googleapis.com/auth/calendar.readonly`. Event data stays on the
local machine; the only network requests go to Google's OAuth and Calendar API
endpoints (or the iCal URLs you provide). Revoke access at
<https://myaccount.google.com/permissions>.
