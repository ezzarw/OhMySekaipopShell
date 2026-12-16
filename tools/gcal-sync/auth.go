package main

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"strings"
	"time"
)

const scopeCalendarReadonly = "https://www.googleapis.com/auth/calendar.readonly"

type oauthClient struct {
	Installed struct {
		ClientID     string `json:"client_id"`
		ClientSecret string `json:"client_secret"`
		AuthURI      string `json:"auth_uri"`
		TokenURI     string `json:"token_uri"`
	} `json:"installed"`
	Web struct {
		ClientID     string `json:"client_id"`
		ClientSecret string `json:"client_secret"`
		AuthURI      string `json:"auth_uri"`
		TokenURI     string `json:"token_uri"`
	} `json:"web"`
}

type oauthToken struct {
	AccessToken  string    `json:"access_token"`
	RefreshToken string    `json:"refresh_token"`
	TokenType    string    `json:"token_type"`
	Expiry       time.Time `json:"expiry"`
}

func (o *oauthClient) id() string {
	if o.Installed.ClientID != "" {
		return o.Installed.ClientID
	}
	return o.Web.ClientID
}
func (o *oauthClient) secret() string {
	if o.Installed.ClientID != "" {
		return o.Installed.ClientSecret
	}
	return o.Web.ClientSecret
}
func (o *oauthClient) tokenURI() string {
	u := o.Installed.TokenURI
	if u == "" {
		u = o.Web.TokenURI
	}
	if u == "" {
		u = "https://oauth2.googleapis.com/token"
	}
	return u
}

func defaultCreds() string {
	return filepathConfig("credentials.json")
}

func defaultToken() string {
	return filepathConfig("token.json")
}

func filepathConfig(name string) string {
	if d, err := os.UserConfigDir(); err == nil {
		return d + "/gcal-sync/" + name
	}
	return os.Getenv("HOME") + "/.config/gcal-sync/" + name
}

func loadOAuthClient(path string) (*oauthClient, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var c oauthClient
	if err := json.Unmarshal(b, &c); err != nil {
		return nil, err
	}
	if c.id() == "" || c.secret() == "" {
		return nil, fmt.Errorf("%s bukan OAuth client JSON (cari file dari Credentials → OAuth client ID → Desktop app)", path)
	}
	return &c, nil
}

func loadToken(path string) (*oauthToken, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var t oauthToken
	if err := json.Unmarshal(b, &t); err != nil {
		return nil, err
	}
	if t.RefreshToken == "" {
		return nil, fmt.Errorf("token di %s tidak punya refresh_token; jalankan `gcal-sync -auth`", path)
	}
	return &t, nil
}

func saveToken(path string, t *oauthToken) error {
	b, err := json.MarshalIndent(t, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(dirOf(path), 0o700); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, append(b, '\n'), 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func dirOf(p string) string {
	i := strings.LastIndexByte(p, '/')
	if i <= 0 {
		return "."
	}
	return p[:i]
}

func randState() string {
	b := make([]byte, 24)
	_, _ = rand.Read(b)
	return base64.RawURLEncoding.EncodeToString(b)
}

// authFlow runs the standard loopback OAuth flow for an installed app and
// writes the resulting token to tokenPath.
func authFlow(credsPath, tokenPath string) error {
	c, err := loadOAuthClient(credsPath)
	if err != nil {
		return err
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer ln.Close()
	port := ln.Addr().(*net.TCPAddr).Port
	redirect := fmt.Sprintf("http://127.0.0.1:%d/callback", port)
	state := randState()

	q := url.Values{}
	q.Set("client_id", c.id())
	q.Set("redirect_uri", redirect)
	q.Set("response_type", "code")
	q.Set("scope", scopeCalendarReadonly)
	q.Set("access_type", "offline")
	q.Set("prompt", "consent")
	q.Set("state", state)
	authURL := "https://accounts.google.com/o/oauth2/v2/auth?" + q.Encode()

	codeCh := make(chan string, 1)
	errCh := make(chan error, 1)
	srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/callback" {
			http.NotFound(w, r)
			return
		}
		if r.URL.Query().Get("state") != state {
			errCh <- fmt.Errorf("state mismatch")
			fmt.Fprintln(w, "State mismatch, silakan ulangi auth.")
			return
		}
		if e := r.URL.Query().Get("error"); e != "" {
			errCh <- fmt.Errorf("authorization denied: %s", e)
			fmt.Fprintf(w, "Ditolak: %s", e)
			return
		}
		code := r.URL.Query().Get("code")
		if code == "" {
			errCh <- fmt.Errorf("no code in callback")
			fmt.Fprintln(w, "No code.")
			return
		}
		fmt.Fprintln(w, "Login berhasil. Kamu bisa tutup tab ini.")
		codeCh <- code
	})}
	go func() { _ = srv.Serve(ln) }()
	defer srv.Close()

	fmt.Println("Buka URL ini di browser kalau tidak terbuka otomatis:")
	fmt.Println(authURL)
	openBrowser(authURL)

	var code string
	select {
	case code = <-codeCh:
	case err := <-errCh:
		return err
	case <-time.After(5 * time.Minute):
		return fmt.Errorf("timeout menunggu login")
	}

	form := url.Values{}
	form.Set("code", code)
	form.Set("client_id", c.id())
	form.Set("client_secret", c.secret())
	form.Set("redirect_uri", redirect)
	form.Set("grant_type", "authorization_code")
	resp, err := http.PostForm(c.tokenURI(), form)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != 200 {
		return fmt.Errorf("token exchange: HTTP %d: %s", resp.StatusCode, strings.TrimSpace(string(body)))
	}
	var tr struct {
		AccessToken  string `json:"access_token"`
		RefreshToken string `json:"refresh_token"`
		TokenType    string `json:"token_type"`
		ExpiresIn    int    `json:"expires_in"`
	}
	if err := json.Unmarshal(body, &tr); err != nil {
		return err
	}
	t := &oauthToken{
		AccessToken:  tr.AccessToken,
		RefreshToken: tr.RefreshToken,
		TokenType:    tr.TokenType,
		Expiry:       time.Now().Add(time.Duration(tr.ExpiresIn) * time.Second),
	}
	if t.RefreshToken == "" {
		return fmt.Errorf("Google tidak mengirim refresh_token; coba revoke akses app lalu jalankan -auth lagi")
	}
	if err := saveToken(tokenPath, t); err != nil {
		return err
	}
	fmt.Println("Token tersimpan di", tokenPath)
	return nil
}

func openBrowser(u string) {
	for _, exe := range []string{"xdg-open", "gio"} {
		if p, err := exec.LookPath(exe); err == nil {
			args := []string{u}
			if exe == "gio" {
				args = []string{"open", u}
			}
			cmd := exec.Command(p, args...)
			if err := cmd.Start(); err == nil {
				go cmd.Wait()
				return
			}
		}
	}
}

// accessToken returns a valid access token, refreshing it if it is about to expire.
func accessToken(credsPath, tokenPath string) (string, error) {
	c, err := loadOAuthClient(credsPath)
	if err != nil {
		return "", err
	}
	t, err := loadToken(tokenPath)
	if err != nil {
		return "", err
	}
	if t.AccessToken != "" && time.Now().Before(t.Expiry.Add(-time.Minute)) {
		return t.AccessToken, nil
	}
	form := url.Values{}
	form.Set("client_id", c.id())
	form.Set("client_secret", c.secret())
	form.Set("refresh_token", t.RefreshToken)
	form.Set("grant_type", "refresh_token")
	resp, err := http.PostForm(c.tokenURI(), form)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != 200 {
		return "", fmt.Errorf("refresh token: HTTP %d: %s", resp.StatusCode, strings.TrimSpace(string(body)))
	}
	var tr struct {
		AccessToken string `json:"access_token"`
		ExpiresIn   int    `json:"expires_in"`
	}
	if err := json.Unmarshal(body, &tr); err != nil {
		return "", err
	}
	t.AccessToken = tr.AccessToken
	t.Expiry = time.Now().Add(time.Duration(tr.ExpiresIn) * time.Second)
	if err := saveToken(tokenPath, t); err != nil {
		return "", err
	}
	return t.AccessToken, nil
}
