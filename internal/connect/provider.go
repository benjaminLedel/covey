// Package connect keeps the Google and Microsoft accounts people connect to
// covey, and which agents may work in them (#985).
//
// covey is an OAuth client here. An account belongs to the login of the person
// who signed in, its refresh token stays in the control plane, and an agent
// gets an access token for one action at a time, in work this person gave it.
package connect

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/mail"
	"net/url"
	"slices"
	"strings"
	"time"

	"golang.org/x/oauth2"
)

// Capabilities are what a person can allow, in the order they are shown in.
// Writing contains reading. The plugins name the same words per action.
var Capabilities = []string{"mail:read", "mail:write", "calendar:read", "calendar:write", "files:read", "files:write"}

// only sorts capabilities into the order above, drops what is none and adds
// the reading that goes with a writing.
func only(caps []string) []string {
	out := []string{}
	for _, c := range Capabilities {
		area, _, _ := strings.Cut(c, ":")
		if slices.Contains(caps, c) || slices.Contains(caps, area+":write") {
			out = append(out, c)
		}
	}
	return out
}

// Provider is where people have accounts. Its name is also the name of the
// target system the agent works with.
type Provider struct {
	Name  string
	Label string
	// API goes behind the address in the credential; only tests set it.
	API string
	// Hosts the plugin talks to.
	Hosts []string

	auth, token string
	me, revoke  string
	// always is asked for with every sign-in, extra with a capability but not
	// needed for it.
	always []string
	scopes map[string][]string
	extra  map[string][]string
	params []oauth2.AuthCodeOption
}

const google = "https://www.googleapis.com/auth/"

// Providers returns a fresh description of each, for a store to work with.
func Providers() map[string]*Provider {
	return map[string]*Provider{
		// #nosec G101 — public addresses and names of permissions, no credentials.
		"google": {
			Name: "google", Label: "Google",
			Hosts:  []string{"gmail.googleapis.com", "www.googleapis.com"},
			auth:   "https://accounts.google.com/o/oauth2/v2/auth",
			token:  "https://oauth2.googleapis.com/token",
			me:     "https://openidconnect.googleapis.com/v1/userinfo",
			revoke: "https://oauth2.googleapis.com/revoke",
			always: []string{"openid", "email"},
			scopes: map[string][]string{
				"mail:read": {google + "gmail.readonly"}, "mail:write": {google + "gmail.modify"},
				"calendar:read": {google + "calendar.events.readonly"}, "calendar:write": {google + "calendar.events"},
				"files:read": {google + "drive.readonly"}, "files:write": {google + "drive"},
			},
			extra: map[string][]string{"calendar:read": {google + "calendar.freebusy"}, "calendar:write": {google + "calendar.freebusy"}},
			// Without consent there is a refresh token only the first time.
			params: []oauth2.AuthCodeOption{oauth2.AccessTypeOffline, oauth2.SetAuthURLParam("prompt", "consent select_account")},
		},
		// #nosec G101 — public addresses and names of permissions, no credentials.
		"microsoft": {
			Name: "microsoft", Label: "Microsoft",
			Hosts: []string{"graph.microsoft.com", "*.sharepoint.com", "*.1drv.com"},
			auth:  "https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize",
			token: "https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token",
			me:    "https://graph.microsoft.com/v1.0/me?$select=mail,userPrincipalName",
			// Microsoft has no way to take back one token; the person removes
			// the app in their account.
			always: []string{"offline_access", "User.Read"},
			scopes: map[string][]string{
				"mail:read": {"Mail.Read"}, "mail:write": {"Mail.ReadWrite", "Mail.Send"},
				"calendar:read": {"Calendars.Read"}, "calendar:write": {"Calendars.ReadWrite"},
				"files:read": {"Files.Read.All"}, "files:write": {"Files.ReadWrite.All"},
			},
			params: []oauth2.AuthCodeOption{oauth2.SetAuthURLParam("prompt", "select_account")},
		},
	}
}

// Systems are the target systems that work in a person's account.
var Systems = []string{"google", "microsoft"}

// IsSystem says whether a target system works in the account of a person
// rather than in one of the agent's.
func IsSystem(name string) bool { return slices.Contains(Systems, name) }

// Client is the application the operator registered with a provider.
type Client struct{ ID, Secret, Tenant string }

func (p *Provider) config(c Client, redirect string, caps []string) *oauth2.Config {
	tenant := c.Tenant
	if tenant == "" {
		tenant = "common"
	}
	in := strings.NewReplacer("{tenant}", url.PathEscape(tenant))
	scopes := slices.Clone(p.always)
	for _, k := range caps {
		area, kind, _ := strings.Cut(k, ":")
		if kind == "read" && slices.Contains(caps, area+":write") {
			continue // contained in the other
		}
		scopes = append(append(scopes, p.scopes[k]...), p.extra[k]...)
	}
	return &oauth2.Config{ClientID: c.ID, ClientSecret: c.Secret, RedirectURL: redirect, Scopes: scopes,
		Endpoint: oauth2.Endpoint{AuthURL: in.Replace(p.auth), TokenURL: in.Replace(p.token), AuthStyle: oauth2.AuthStyleInParams}}
}

// granted reads from a token what the person allowed, which can be less than
// what was asked for: both providers let them untick.
func (p *Provider) granted(tok *oauth2.Token, asked []string) []string {
	scope, _ := tok.Extra("scope").(string)
	if strings.TrimSpace(scope) == "" {
		return asked // left out means as asked (RFC 6749, 5.1)
	}
	has := map[string]bool{}
	for _, s := range strings.Fields(scope) {
		has[strings.ToLower(strings.TrimPrefix(s, "https://graph.microsoft.com/"))] = true
	}
	out := []string{}
	for k, need := range p.scopes {
		if !slices.ContainsFunc(need, func(s string) bool { return !has[strings.ToLower(s)] }) {
			out = append(out, k)
		}
	}
	return only(out)
}

// whose asks the provider for the address of the account.
func (p *Provider) whose(ctx context.Context, hc *http.Client, token string) (string, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, p.me, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := hc.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("%s did not say whose account this is (HTTP %d)", p.Label, resp.StatusCode)
	}
	var who struct {
		Email     string `json:"email"`
		Mail      string `json:"mail"`
		Principal string `json:"userPrincipalName"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 64<<10)).Decode(&who); err != nil {
		return "", err
	}
	for _, s := range []string{who.Email, who.Mail, who.Principal} {
		if a, err := mail.ParseAddress(s); err == nil && a.Address == s && !strings.ContainsAny(s, " \t\"") {
			return s, nil
		}
	}
	return "", errors.New(p.Label + " named no address for this account")
}

func (p *Provider) takeBack(ctx context.Context, hc *http.Client, token string) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, p.revoke, strings.NewReader(url.Values{"token": {token}}.Encode()))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := hc.Do(req)
	if err != nil {
		return err
	}
	resp.Body.Close()
	// 400: it did not hold any more, which is what was wanted.
	if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusBadRequest {
		return fmt.Errorf("%s answered HTTP %d", p.Label, resp.StatusCode)
	}
	return nil
}

var defaultHTTP = &http.Client{Timeout: 20 * time.Second}

// MoveTo points the provider at a stand-in, for tests.
func (p *Provider) MoveTo(base string) {
	p.auth, p.token, p.me, p.API = base+"/authorize", base+"/token", base+"/me", "api="+base
	if p.revoke != "" {
		p.revoke = base + "/revoke"
	}
}
