package workspace

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/claudeapi"
	"covey/internal/identity"
)

// The gateway: how the sandboxes of a workspace reach a model.
//
// In an organisation the sandbox gets the organisation's own credential. Here
// the credential is the platform's and the person at the keyboard is somebody
// else, with an agent that does what they say and perhaps on their own
// computer. So the sandbox gets a token for this gateway instead, good for one
// agent and only while that agent is at work, and the gateway puts the access
// on, counts what comes back and stops at the limit.

// GatewayPath is where the engine's base URL points (ANTHROPIC_BASE_URL).
const GatewayPath = "/api/llm"

// EngineURLEnv points the engine in a workspace's sandbox at the gateway
// instead of the provider. It is the engine's own variable, so that a sandbox
// image from before the gateway follows it too. Like COVEY_WS_URL it is an
// address of the control plane, and a runner that translates the one for its
// host translates the other.
const EngineURLEnv = "ANTHROPIC_BASE_URL"

// Audience of the token a sandbox signs in to the gateway with.
const Audience = "llm"

// TokenTTL covers the longest run. What makes the token short-lived is the
// agent's state, asked at every call.
const TokenTTL = 24 * time.Hour

const (
	maxBody = 40 << 20
	// maxInFlight bounds how far the calls already running can overshoot the
	// limit: three agents with a few sub-runs each.
	maxInFlight = 6
	callTimeout = 15 * time.Minute
)

// ExhaustedText is how a refused call reads. The orchestrator recognises a run
// that ended on it and keeps its task (Refused).
const ExhaustedText = "the monthly model allowance of this workspace is used up"

// Refused says whether a run failed because the workspace may not call a model
// now, which waiting or the operator changes and the task cannot help.
func Refused(errText string) bool { return strings.Contains(errText, ExhaustedText) }

type Gateway struct {
	Store    *Store
	Identity identity.Provider
	// Upstream is the provider's address.
	Upstream string
	Client   *http.Client

	mu       sync.Mutex
	inFlight map[uuid.UUID]int
}

func refuse(w http.ResponseWriter, status int, kind, msg string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]any{"type": "error",
		"error": map[string]string{"type": kind, "message": msg}})
}

func (g *Gateway) enter(org uuid.UUID) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.inFlight == nil {
		g.inFlight = map[uuid.UUID]int{}
	}
	if g.inFlight[org] >= maxInFlight {
		return false
	}
	g.inFlight[org]++
	return true
}

func (g *Gateway) exit(org uuid.UUID) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.inFlight[org]--; g.inFlight[org] <= 0 {
		delete(g.inFlight, org)
	}
}

// caller is the agent behind a request, if it may call a model at all.
func (g *Gateway) caller(r *http.Request) (agents.Agent, error) {
	tok := strings.TrimSpace(strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer "))
	if tok == "" {
		tok = r.Header.Get("X-Api-Key")
	}
	id, err := g.Identity.VerifyAgentToken(r.Context(), tok, Audience)
	if err != nil {
		return agents.Agent{}, err
	}
	a, err := g.Store.Agents.Get(r.Context(), id)
	if err != nil {
		return agents.Agent{}, err
	}
	if a.Killed {
		return agents.Agent{}, errors.New("the agent is stopped")
	}
	switch a.Status {
	case agents.StatusTriggered, agents.StatusTriage, agents.StatusWorking:
		return a, nil
	}
	return agents.Agent{}, errors.New("the agent is not at work")
}

// allowed is the part of a request the gateway reads. Everything else is the
// engine's and passes unread.
type allowed struct {
	Model        string          `json:"model"`
	Stream       bool            `json:"stream"`
	Speed        string          `json:"speed"`
	InferenceGeo string          `json:"inference_geo"`
	Fallbacks    json.RawMessage `json:"fallbacks"`
	Container    json.RawMessage `json:"container"`
	MCPServers   json.RawMessage `json:"mcp_servers"`
	Tools        []struct {
		Type string `json:"type"`
	} `json:"tools"`
}

func given(raw json.RawMessage) bool {
	return len(raw) > 0 && string(raw) != "null" && string(raw) != "[]"
}

// objection names what cannot be let through on any access: everything whose
// price does not follow from the model and the tokens.
func (a allowed) objection() string {
	switch {
	case a.Speed != "" && a.Speed != "standard":
		return "fast mode is not available in a personal workspace"
	case a.InferenceGeo != "" && a.InferenceGeo != "global":
		return "inference_geo is not available in a personal workspace"
	case given(a.Fallbacks), given(a.Container), given(a.MCPServers):
		return "fallbacks, containers and MCP servers of the provider are not available in a personal workspace"
	}
	for _, t := range a.Tools {
		if strings.HasPrefix(t.Type, "code_execution") {
			return "the provider's code execution is not available in a personal workspace"
		}
	}
	return ""
}

func (g *Gateway) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, GatewayPath)
	if r.Method != http.MethodPost || (path != "/v1/messages" && path != "/v1/messages/count_tokens") {
		refuse(w, http.StatusNotFound, "not_found_error", "not found")
		return
	}
	a, err := g.caller(r)
	if err != nil {
		refuse(w, http.StatusUnauthorized, "authentication_error", "this token opens nothing here, or no longer")
		return
	}
	ctx := r.Context()
	al, acc, err := g.Store.AllowanceAndAccess(ctx, a.OrgID)
	switch {
	case errors.Is(err, ErrNotFound):
		refuse(w, http.StatusForbidden, "permission_error", "only personal workspaces use this access")
		return
	case err != nil:
		refuse(w, http.StatusServiceUnavailable, "api_error", "the allowance cannot be checked right now")
		return
	case !al.Open():
		refuse(w, http.StatusForbidden, "permission_error", ExhaustedText)
		return
	}
	if acc.DirectSubscription() {
		refuse(w, http.StatusServiceUnavailable, "api_error", "the platform's model access cannot be read")
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBody))
	if err != nil {
		refuse(w, http.StatusRequestEntityTooLarge, "request_too_large", "the request is too large")
		return
	}
	var req allowed
	if err := json.Unmarshal(body, &req); err != nil {
		refuse(w, http.StatusBadRequest, "invalid_request_error", "the request is not readable")
		return
	}
	if msg := acc.objection(req); msg != "" {
		refuse(w, http.StatusBadRequest, "invalid_request_error", msg)
		return
	}
	if body, err = acc.body(body); err != nil {
		refuse(w, http.StatusBadRequest, "invalid_request_error", "the request is not readable")
		return
	}
	if !g.enter(a.OrgID) {
		w.Header().Set("Retry-After", "5")
		refuse(w, http.StatusTooManyRequests, "rate_limit_error", "too many model calls at once in this workspace")
		return
	}
	defer g.exit(a.OrgID)

	// Not the request's context: a client that hangs up before the last event
	// has still used what was generated, and the count comes at the end.
	up, cancel := context.WithTimeout(context.WithoutCancel(ctx), callTimeout)
	defer cancel()
	target := acc.upstream(g.Upstream) + path
	if r.URL.Query().Get("beta") == "true" {
		target += "?beta=true"
	}
	out, err := http.NewRequestWithContext(up, http.MethodPost, target, bytes.NewReader(body))
	if err != nil {
		refuse(w, http.StatusInternalServerError, "api_error", "the request could not be passed on")
		return
	}
	for _, h := range []string{"Anthropic-Version", "Anthropic-Beta", "Accept"} {
		for _, v := range r.Header.Values(h) {
			out.Header.Add(h, v)
		}
	}
	out.Header.Set("Content-Type", "application/json")
	switch {
	case acc.usesOAuth():
		claudeapi.AuthorizeSubscription(out.Header, acc.Key)
	case !acc.foreign():
		out.Header.Set("X-Api-Key", acc.Key)
	case acc.Key != "":
		out.Header.Set("Authorization", "Bearer "+acc.Key)
	}
	client := g.Client
	if client == nil {
		client = http.DefaultClient
	}
	res, err := client.Do(out)
	if err != nil {
		g.Store.Log.Warn("workspace gateway: provider not reached", "agent", a.ID, "err", err)
		refuse(w, http.StatusBadGateway, "api_error", "the model provider cannot be reached")
		return
	}
	defer res.Body.Close()
	if res.StatusCode == http.StatusUnauthorized || res.StatusCode == http.StatusForbidden {
		// The platform's key, not the caller's token: the operator's to mend.
		g.Store.Log.Error("workspace gateway: the provider refuses the platform's model access", "status", res.StatusCode)
		refuse(w, http.StatusBadGateway, "api_error", "the platform's model access is not accepted by the provider")
		return
	}
	for _, h := range []string{"Content-Type", "Retry-After", "Request-Id"} {
		if v := res.Header.Get(h); v != "" {
			w.Header().Set(h, v)
		}
	}
	w.WriteHeader(res.StatusCode)

	m := meter{model: req.Model}
	if strings.HasPrefix(res.Header.Get("Content-Type"), "text/event-stream") {
		m.stream(w, res.Body)
	} else {
		raw, _ := io.ReadAll(io.LimitReader(res.Body, maxBody))
		_, _ = w.Write(raw)
		m.whole(raw)
	}
	if path != "/v1/messages" {
		return
	}
	if !m.seen {
		if res.StatusCode == http.StatusOK {
			// Nothing to count is nothing that holds the limit.
			g.Store.Log.Warn("workspace gateway: an answer without a usage count was not booked", "agent", a.ID, "access", acc.Kind)
		}
		return
	}
	if err := g.Store.Book(up, a.OrgID, a.ID, acc.usage(m.model, m.tokens)); err != nil {
		g.Store.Log.Error("workspace gateway: a model call could not be booked", "org", a.OrgID, "agent", a.ID, "err", err)
	}
}

// meter reads the usage out of an answer on its way through.
type meter struct {
	model  string
	tokens tokens
	seen   bool
}

func (m *meter) note(model string, t *tokens) {
	if model != "" {
		m.model = model
	}
	if t != nil {
		m.tokens.merge(*t)
		m.seen = true
	}
}

func (m *meter) whole(raw []byte) {
	var a struct {
		Model string  `json:"model"`
		Usage *tokens `json:"usage"`
	}
	if json.Unmarshal(raw, &a) == nil {
		m.note(a.Model, a.Usage)
	}
}

// stream passes the events on line by line. A reader that has gone away does
// not end it: the last event carries the count.
func (m *meter) stream(w http.ResponseWriter, body io.Reader) {
	flush := http.NewResponseController(w)
	in := bufio.NewReaderSize(body, 64<<10)
	gone := false
	for {
		line, err := in.ReadBytes('\n')
		if len(line) > 0 {
			if !gone {
				if _, werr := w.Write(line); werr != nil {
					gone = true
				} else if len(bytes.TrimSpace(line)) == 0 {
					_ = flush.Flush()
				}
			}
			m.event(line)
		}
		if err != nil {
			if !gone {
				_ = flush.Flush()
			}
			return
		}
	}
}

func (m *meter) event(line []byte) {
	data, ok := bytes.CutPrefix(line, []byte("data:"))
	if !ok || !bytes.Contains(data, []byte(`"usage"`)) {
		return
	}
	var e struct {
		Type    string  `json:"type"`
		Usage   *tokens `json:"usage"`
		Message struct {
			Model string  `json:"model"`
			Usage *tokens `json:"usage"`
		} `json:"message"`
	}
	if json.Unmarshal(data, &e) != nil {
		return
	}
	switch e.Type {
	case "message_start":
		m.note(e.Message.Model, e.Message.Usage)
	case "message_delta":
		m.note("", e.Usage)
	}
}
