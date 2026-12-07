package integration

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/benjaminLedel/covey-plugin-sdk/target"
	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/secrets"
)

// provTestSystem is a target system that can create and revoke an agent's
// credential from an administrative one — automatic access provisioning
// (#791) without a real GitLab.
type provTestSystem struct{}

var provState struct {
	sync.Mutex
	minted      int
	specs       []target.ProvisionSpec
	admins      []string
	revoked     []string
	failMint    error
	failRevoke  error
	revokeSpecs []target.ProvisionSpec
}

func init() {
	target.Register(target.Descriptor{
		Name: "provtest", Label: "Provtest", Kind: "builtin",
		Scopes: []string{"read", "write"}, ProvisionParams: []string{"group"},
		System: provTestSystem{},
	})
}

func (provTestSystem) Name() string { return "provtest" }
func (provTestSystem) ActionSubject(action string, _ json.RawMessage) string {
	return "provtest:" + action
}
func (provTestSystem) PromptDoc() string { return "" }
func (provTestSystem) Execute(context.Context, string, json.RawMessage, target.Credential) (any, error) {
	return map[string]any{}, nil
}

func (provTestSystem) Provision(_ context.Context, admin target.Credential, spec target.ProvisionSpec) (target.Credential, target.CredentialInfo, error) {
	provState.Lock()
	defer provState.Unlock()
	if provState.failMint != nil {
		return target.Credential{}, target.CredentialInfo{}, provState.failMint
	}
	provState.minted++
	provState.specs = append(provState.specs, spec)
	provState.admins = append(provState.admins, admin.Token)
	exp := time.Now().Add(300 * 24 * time.Hour)
	return target.Credential{BaseURL: admin.BaseURL, Token: fmt.Sprintf("agent-token-%d-%s", provState.minted, spec.AgentSlug)},
		target.CredentialInfo{ID: fmt.Sprintf("tok-%d", provState.minted), ExpiresAt: &exp, Rotatable: true}, nil
}

func (provTestSystem) Deprovision(_ context.Context, _ target.Credential, spec target.ProvisionSpec, id string) error {
	provState.Lock()
	defer provState.Unlock()
	if provState.failRevoke != nil {
		return provState.failRevoke
	}
	provState.revoked = append(provState.revoked, id)
	provState.revokeSpecs = append(provState.revokeSpecs, spec)
	return nil
}

func resetProvState() {
	provState.Lock()
	defer provState.Unlock()
	provState.minted = 0
	provState.specs, provState.admins, provState.revoked, provState.revokeSpecs = nil, nil, nil, nil
	provState.failMint, provState.failRevoke = nil, nil
}

func provMinted() int {
	provState.Lock()
	defer provState.Unlock()
	return provState.minted
}

func provRevoked() []string {
	provState.Lock()
	defer provState.Unlock()
	return append([]string(nil), provState.revoked...)
}

// TestAccessProvisioning walks the feature end to end through the API:
// switched off nothing happens; switched on, hiring creates the agent's own
// token, marked as covey's and never shown; an agent with its own token is
// left alone; a failure blocks the hiring; deleting revokes what covey made
// and only that, and a revocation that fails is reported, not fatal.
func TestAccessProvisioning(t *testing.T) {
	resetProvState()
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPatch, "/api/v1/targets/provtest", map[string]any{"enabled": true}, http.StatusOK)
	for k, v := range map[string]string{
		"provtest_url":               "https://provtest.invalid",
		"provtest_provisioner_token": "admin-secret-value",
		"provtest_provisioner_group": "acme/agents",
	} {
		if err := s.secrets.Put(ctx, s.orgID, k, v); err != nil {
			t.Fatal(err)
		}
	}
	draft := func(slug, access string) agents.Agent {
		t.Helper()
		a, err := s.registry.CreateDraft(ctx, s.orgID, slug, "Agent "+slug, "mock", &s.adminID)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.registry.SaveConfig(ctx, a.ID, map[string]string{
			"SOUL.md": "# " + slug + "\n\n## Role\nWorks.", "ACCESS.md": access,
		}, &s.adminID); err != nil {
			t.Fatal(err)
		}
		return a
	}
	hire := func(a agents.Agent, want int) map[string]any {
		t.Helper()
		return admin.expect(http.MethodPost, "/api/v1/agents/"+a.ID.String()+"/hire", nil, want)
	}
	ownToken := func(a agents.Agent) (secrets.Stored, bool) {
		st, err := s.secrets.Lookup(ctx, s.orgID, a.ID, "provtest_token")
		return st, err == nil && st.AgentID != nil
	}

	// Off by default: hiring does what it always did.
	got := admin.expect(http.MethodGet, "/api/v1/org/access-provisioning", nil, http.StatusOK)
	if got["enabled"] != false {
		t.Fatalf("off by default: %v", got)
	}
	off := draft("off", "- system: provtest scope: read")
	hire(off, http.StatusOK)
	if _, ok := ownToken(off); ok || provMinted() != 0 {
		t.Fatal("with provisioning off, hiring creates nothing")
	}

	// Switched on — by security, and the systems list names what is needed.
	got = admin.expect(http.MethodPatch, "/api/v1/org/access-provisioning", map[string]any{"enabled": true}, http.StatusOK)
	if got["enabled"] != true {
		t.Fatalf("switch: %v", got)
	}
	got = admin.expect(http.MethodGet, "/api/v1/org/access-provisioning", nil, http.StatusOK)
	raw, _ := json.Marshal(got["systems"])
	if !strings.Contains(string(raw), `"name":"provtest"`) || !strings.Contains(string(raw), `"provtest_provisioner_group"`) ||
		!strings.Contains(string(raw), `"missing":[]`) {
		t.Fatalf("the systems list names the provisioner secrets: %s", raw)
	}
	if strings.Contains(string(raw), "admin-secret-value") {
		t.Fatal("names only, never a value")
	}

	// Hiring provisions the agent's own token.
	ada := draft("ada", "- system: provtest scope: read")
	hired := hire(ada, http.StatusOK)
	if hired["hired_at"] == nil {
		t.Fatalf("the agent is hired: %v", hired)
	}
	st, ok := ownToken(ada)
	if !ok || !st.Provisioned || !st.Sensitive || st.CredentialID != "tok-1" || !st.Rotatable || st.ExpiresAt == nil {
		t.Fatalf("the agent's own token, marked as covey's: %+v", st)
	}
	if v, _ := s.secrets.Open(ctx, st.Ref); v != "agent-token-1-ada" {
		t.Fatalf("stored value = %q", v)
	}
	if u, err := s.secrets.Resolve(ctx, s.orgID, ada.ID, "provtest_url"); err != nil || u != "https://provtest.invalid" {
		t.Fatalf("the endpoint reaches the agent: %q %v", u, err)
	}
	provState.Lock()
	spec, adminTok := provState.specs[0], provState.admins[0]
	provState.Unlock()
	if spec.AgentSlug != "ada" || spec.Params["group"] != "acme/agents" || len(spec.Scopes) != 1 || spec.Scopes[0] != "read" || adminTok != "admin-secret-value" {
		t.Fatalf("spec = %+v admin = %q", spec, adminTok)
	}
	var provisioned int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM recording_events
		WHERE agent_id=$1 AND kind='credential' AND (payload->>'provisioned')::bool`, ada.ID).Scan(&provisioned); err != nil {
		t.Fatal(err)
	}
	if provisioned != 1 {
		t.Fatalf("the provisioning stands in the agent's recording: %d", provisioned)
	}
	// The API shows the mark, never the value.
	resp := admin.do(http.MethodGet, "/api/v1/agents/"+ada.ID.String()+"/secrets", nil)
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), `"provisioned":true`) || strings.Contains(string(body), "agent-token-1-ada") {
		t.Fatalf("agent secrets: HTTP %d %s", resp.StatusCode, body)
	}
	var recBody string
	_ = s.pool.QueryRow(ctx, `SELECT coalesce(string_agg(payload::text, ' '), '') FROM recording_events WHERE agent_id=$1`, ada.ID).Scan(&recBody)
	if strings.Contains(recBody, "agent-token-1-ada") || strings.Contains(recBody, "admin-secret-value") {
		t.Fatal("no token in the recording")
	}

	// Idempotent: a second call finds the agent's own token and creates nothing.
	if done, err := s.orch.ProvisionAccess(ctx, ada); err != nil || len(done) != 0 || provMinted() != 1 {
		t.Fatalf("second provisioning: %v %v minted=%d", done, err, provMinted())
	}
	hire(ada, http.StatusOK)
	if provMinted() != 1 {
		t.Fatal("a second click creates nothing")
	}

	// An agent with its own token is left alone.
	own := draft("own", "- system: provtest scope: read,write")
	if err := s.secrets.PutAgent(ctx, s.orgID, own.ID, "provtest_token", "hand-made"); err != nil {
		t.Fatal(err)
	}
	hire(own, http.StatusOK)
	if st, _ := ownToken(own); st.Provisioned || provMinted() != 1 {
		t.Fatalf("a hand-made token is not covey's: %+v minted=%d", st, provMinted())
	}

	// A failure blocks the hiring, names system and reason, and leaves a draft.
	provState.Lock()
	provState.failMint = errors.New("403 Forbidden: insufficient permission on the group")
	provState.Unlock()
	broken := draft("broken", "- system: provtest scope: write")
	resp = admin.do(http.MethodPost, "/api/v1/agents/"+broken.ID.String()+"/hire", nil)
	body, _ = io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadGateway || !strings.Contains(string(body), "Provtest") ||
		!strings.Contains(string(body), "insufficient permission") || strings.Contains(string(body), "admin-secret-value") {
		t.Fatalf("hire with a failing provisioning: HTTP %d %s", resp.StatusCode, body)
	}
	if a, _ := s.registry.Get(ctx, broken.ID); !a.Draft() {
		t.Fatal("a failed provisioning leaves a draft")
	}
	provState.Lock()
	provState.failMint = nil
	provState.Unlock()

	// Deleting revokes what covey created — by the id, with the group — and
	// nothing else.
	admin.expect(http.MethodDelete, "/api/v1/agents/"+ada.ID.String(), nil, http.StatusOK)
	if r := provRevoked(); len(r) != 1 || r[0] != "tok-1" {
		t.Fatalf("revoked = %v", r)
	}
	provState.Lock()
	rs := provState.revokeSpecs[0]
	provState.Unlock()
	if rs.Params["group"] != "acme/agents" || rs.AgentSlug != "ada" {
		t.Fatalf("revoke spec = %+v", rs)
	}
	admin.expect(http.MethodDelete, "/api/v1/agents/"+own.ID.String(), nil, http.StatusOK)
	if r := provRevoked(); len(r) != 1 {
		t.Fatalf("a hand-made token is never revoked: %v", r)
	}
	if n := s.notificationCount(t); n != 0 {
		t.Fatalf("nothing to report yet: %d", n)
	}

	// A revocation that fails does not keep the agent, and a person hears.
	bob := draft("bob", "- system: provtest scope: read")
	hire(bob, http.StatusOK)
	provState.Lock()
	provState.failRevoke = errors.New("502 Bad Gateway")
	provState.Unlock()
	admin.expect(http.MethodDelete, "/api/v1/agents/"+bob.ID.String(), nil, http.StatusOK)
	if _, err := s.registry.Get(ctx, bob.ID); err == nil {
		t.Fatal("the agent is deleted anyway")
	}
	var title string
	if err := s.pool.QueryRow(ctx, `SELECT title FROM notifications WHERE kind='credential' LIMIT 1`).Scan(&title); err != nil {
		t.Fatalf("a failed revocation is reported: %v", err)
	}
	if !strings.Contains(title, "Could not revoke") || !strings.Contains(title, "bob") || strings.Contains(title, "agent-token") {
		t.Fatalf("notification = %q", title)
	}
	_ = uuid.Nil
}

// TestAccessProvisioningNeedsTheURL: without the organisation's URL there is
// nowhere to create the token — the hiring says so, as the organisation's
// setup to fix (412), before any call to the target system.
func TestAccessProvisioningNeedsTheURL(t *testing.T) {
	resetProvState()
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPatch, "/api/v1/targets/provtest", map[string]any{"enabled": true}, http.StatusOK)
	admin.expect(http.MethodPatch, "/api/v1/org/access-provisioning", map[string]any{"enabled": true}, http.StatusOK)
	if err := s.secrets.Put(ctx, s.orgID, "provtest_provisioner_token", "admin"); err != nil {
		t.Fatal(err)
	}
	a, err := s.registry.CreateDraft(ctx, s.orgID, "nourl", "No URL", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, a.ID, map[string]string{
		"SOUL.md": "# x\n\n## Role\nx.", "ACCESS.md": "- system: provtest scope: read",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	resp := admin.do(http.MethodPost, "/api/v1/agents/"+a.ID.String()+"/hire", nil)
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusPreconditionFailed || !strings.Contains(string(body), "provtest_url") {
		t.Fatalf("HTTP %d %s", resp.StatusCode, body)
	}
	if provMinted() != 0 {
		t.Fatal("nothing was asked of the target system")
	}
}

// TestApplicationsHireWithProvisioning: a draft whose only missing secret is
// the agent's own token, which provisioning creates on hire, is ready — in
// GET /applications and in the batch hire, which then provisions it. Without
// a provisioner token the same draft stays missing.
func TestApplicationsHireWithProvisioning(t *testing.T) {
	resetProvState()
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPatch, "/api/v1/targets/provtest", map[string]any{"enabled": true}, http.StatusOK)
	admin.expect(http.MethodPatch, "/api/v1/org/access-provisioning", map[string]any{"enabled": true}, http.StatusOK)
	if err := s.secrets.Put(ctx, s.orgID, "provtest_url", "https://provtest.invalid"); err != nil {
		t.Fatal(err)
	}
	a, err := s.registry.CreateDraft(ctx, s.orgID, "batch", "Batch", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, a.ID, map[string]string{
		"SOUL.md": "# x\n\n## Role\nx.", "ACCESS.md": "- system: provtest scope: write",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	hireBatch := func() map[string]any {
		t.Helper()
		out := admin.expect(http.MethodPost, "/api/v1/applications/hire", map[string]any{"ids": []string{a.ID.String()}}, http.StatusOK)
		return out["results"].([]any)[0].(map[string]any)
	}

	// No provisioner token yet: the agent's token is missing.
	if r := hireBatch(); r["ok"] == true || !strings.Contains(fmt.Sprint(r["error"]), "provtest_token") {
		t.Fatalf("without a provisioner the token is missing: %v", r)
	}

	if err := s.secrets.Put(ctx, s.orgID, "provtest_provisioner_token", "admin-secret-value"); err != nil {
		t.Fatal(err)
	}
	list := admin.expectList(http.MethodGet, "/api/v1/applications", nil, http.StatusOK)
	raw, _ := json.Marshal(list)
	if !strings.Contains(string(raw), `"credentials":"provisioned on hire"`) || !strings.Contains(string(raw), `"ready":true`) {
		t.Fatalf("the application is ready, its token provisioned on hire: %s", raw)
	}
	if r := hireBatch(); r["ok"] != true {
		t.Fatalf("the batch hires it: %v", r)
	}
	if provMinted() != 1 {
		t.Fatalf("hiring provisioned the token once, minted %d", provMinted())
	}
}
