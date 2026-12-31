package daemon

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"covey/internal/reqlog"
	"github.com/benjaminLedel/covey-plugin-sdk/target"
)

// actionProxy is the sandbox's local tool layer: the runtime talks to it and
// nothing else (http://127.0.0.1:<port>/actions/<system>/<action>). Every action
// is decided centrally against the guard-rails, executed with brokered
// credentials and recorded — secrets never reach the runtime.
type actionProxy struct {
	client *Client
	taskID string
	srv    *http.Server
	ln     net.Listener
	// tools are the target systems granted to the agent — the tool list of the
	// MCP route (actionmcp.go). Empty means: only the shell route exists.
	tools []ActionTool
	// callers decides which processes of the sandbox may use this proxy.
	callers callers
	// fetchSecret resolves a {{secret:<key>}} placeholder. Defaults to
	// client.secret (a real, uncached control-plane round-trip); tests set
	// this directly to a stub instead of standing up a fake connection.
	fetchSecret func(ctx context.Context, key, taskID string) (InjectSecret, error)
	// fetchLogin is the same for browser/login (#961).
	fetchLogin func(ctx context.Context, req RequestLogin) (InjectLogin, error)
	// fetchDetails is the same for browser/fill_person (#962).
	fetchDetails func(ctx context.Context, req RequestDetails) (map[string]string, error)
	// fetchCard is the same for browser/pay (#983).
	fetchCard func(ctx context.Context, req RequestPurchase) (InjectCard, error)
}

func (c *Client) startActionProxy(ctx context.Context, taskID string, tools []ActionTool) (*actionProxy, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	p := &actionProxy{client: c, taskID: taskID, ln: ln, tools: tools, fetchSecret: c.secret, fetchLogin: c.login, fetchDetails: c.details, fetchCard: c.card}
	mux := http.NewServeMux()
	mux.HandleFunc("POST /actions/{system}/{action}", p.handle)
	// The same actions once more as MCP tools — one door onto the same room
	// (see actionmcp.go for why).
	mux.HandleFunc("POST /mcp", p.handleMCP)
	p.srv = &http.Server{
		Handler:     p.only(mux),
		BaseContext: func(net.Listener) context.Context { return ctx },
		// The action proxy listens on loopback INSIDE the sandbox — exactly
		// where the runtime runs. A hanging call must not occupy the connection
		// indefinitely.
		ReadHeaderTimeout: 20 * time.Second,
	}
	c.mu.Lock()
	c.proxy = p
	c.mu.Unlock()
	go p.srv.Serve(ln)
	return p, nil
}

func (p *actionProxy) Port() string {
	return strconv.Itoa(p.ln.Addr().(*net.TCPAddr).Port)
}

func (p *actionProxy) Close() error { return p.srv.Close() }

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(v)
}

func (p *actionProxy) handle(w http.ResponseWriter, r *http.Request) {
	var params json.RawMessage
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&params); err != nil {
		params = json.RawMessage(`{}`)
	}
	writeJSON(w, p.run(r.Context(), r.PathValue("system"), r.PathValue("action"), params))
}

// CredentialRejected reads an action's error for the one thing worth telling
// the secret store: the target system refused the credential itself. A plugin
// built against the SDK says so in the error's type; one whose error has a
// method CredentialRejected is asked, and its no counts as well: GitLab answers
// an approval it does not permit with a 401, and only the plugin knows that.
// One that only formats what it saw is read by its text — a 401 is that
// statement in any plugin's words, a 403 is not (that is a permission, and
// marking the secret for it would be wrong in the way that matters).
func CredentialRejected(err error) bool {
	if err == nil {
		return false
	}
	if target.IsCredentialRejected(err) {
		return true
	}
	var says interface{ CredentialRejected() bool }
	if errors.As(err, &says) {
		return says.CredentialRejected()
	}
	t := strings.ToLower(err.Error())
	return strings.Contains(t, "http 401") || strings.Contains(t, "401 unauthorized") ||
		strings.Contains(t, "status 401") || strings.Contains(t, "(401)")
}

// run is the one path an action takes, whichever door it came through (shell or
// MCP): guard-rail decision, brokered execution, recording. Returns what the
// caller sends back — a map, so a plugin's arbitrary result travels unchanged.
func (p *actionProxy) run(ctx context.Context, system, action string, params json.RawMessage) any {
	// "covey" is not an external target system but a meta action towards the
	// control plane itself (no credentials, no guard-rail check).
	if system == "covey" {
		return p.controlPlane(ctx, action, params)
	}

	// A person has the browser (#887): the agent waits. Before the decision,
	// so that an approval is not spent on an action that did not run.
	if system == "browser" && !p.client.browser.wait(ctx, holdPatience) {
		return map[string]string{"status": "held", "reason": "A person is using or has paused your browser. " +
			"Nothing was done. Try the same action again; if it stays held, go on with other work " +
			"or say in your result what is left. When you get the browser back, look at the page first: it may have changed."}
	}

	if system == "browser" && action == "pay" {
		p.client.followSignIn(ctx)
		return p.pay(ctx, params)
	}

	subject := p.actionSubject(ctx, system, action, params)

	dec, err := p.client.checkPluginAction(ctx, p.taskID, subject, action, params)
	if err != nil {
		return map[string]string{"status": "error", "error": err.Error()}
	}
	switch dec.Status {
	case "denied":
		return map[string]string{"status": "denied", "reason": dec.Reason}
	case "pending":
		return map[string]string{
			"status":          "pending_approval",
			"approval_id":     dec.ApprovalID,
			"correlation_key": dec.CorrelationKey,
		}
	}

	// A system whose credential is the installation's runs in the control
	// plane (#710): the daemon carries the call over and never holds it.
	if p.runsInControlPlane(ctx, system) {
		return p.platformAction(ctx, system, action, subject, dec.ApprovalID, params)
	}

	// Artifact sink: a plugin (e.g. browser screenshot) can pass an image
	// through for the recording without putting it into the runtime result.
	var artifact *target.Artifact
	ctx = target.WithArtifactSink(ctx, func(a target.Artifact) { artifact = &a })
	// Request sink: the HTTP requests the plugin makes along the way go to the
	// control plane as separate events (request log). The sink hangs off the
	// context so it applies to this action only.
	ctx = reqlog.WithSink(ctx, p.httpSink(system))

	stepDone := func(bool) {}
	if system == "browser" {
		p.client.followSignIn(ctx)
		stepDone = p.client.browser.begin(action, params)
	}
	var (
		data        any
		substituted map[string]string
	)
	switch system + "/" + action {
	case "browser/login":
		data, substituted, err = p.signIn(ctx, params)
	case "browser/sign_up":
		data, substituted, err = p.signUp(ctx)
	case "browser/fill_person":
		data, err = p.fillPerson(ctx)
	default:
		data, substituted, err = p.execute(ctx, system, action, params)
	}
	stepDone(err == nil)
	// A value substituted for {{secret:<key>}} goes into the action, not back
	// into the model: a command that prints it (echo, a curl that reflects
	// the request) would otherwise hand it to the conversation and the
	// recording that the placeholder exists to keep it out of (#691).
	data = maskSecrets(data, substituted)
	result := map[string]any{"status": "ok", "data": data}
	if err != nil {
		result = map[string]any{"status": "error", "error": maskSecretText(err.Error(), substituted)}
	}
	// Action + outcome into the recording (kind=action). An artifact travels
	// along base64-encoded; the orchestrator stores it as a blob and replaces it
	// with a reference (the bytes never land in the JSONB).
	auditMap := map[string]any{"action": subject, "params": params, "ok": err == nil}
	if err != nil && CredentialRejected(err) {
		// The target system refused the credential itself. Said in the event,
		// the control plane marks the stored secret — and the cached copy
		// here is forgotten, so the next action asks again rather than
		// walking into the same wall for the rest of the TTL.
		auditMap["credential_rejected"] = true
		auditMap["error"] = err.Error()
		p.client.forgetCredential(system)
	}
	if artifact != nil && len(artifact.Bytes) > 0 {
		auditMap["image_b64"] = base64.StdEncoding.EncodeToString(artifact.Bytes)
		auditMap["image_mime"] = artifact.MIME
	}
	audit, _ := json.Marshal(auditMap)
	_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
	return result
}

// httpSink sends every HTTP request of a plugin as event(kind=http) to the
// control plane — where it lands in the request log. The call must not hold up
// the action path: send() writes buffered onto the WebSocket, errors are
// swallowed (diagnostic data, not an audit trail). The plugin does not always
// know the system from the URL — the proxy fills it in from the path.
func (p *actionProxy) httpSink(system string) reqlog.Sink {
	return func(e reqlog.Entry) {
		if e.System == "" {
			e.System = system
		}
		e.TaskID = p.taskID
		payload, err := json.Marshal(e)
		if err != nil {
			return
		}
		_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: EventKindHTTP, Payload: payload})
	}
}

// handleControlPlane serves meta actions (system="covey") that concern the
// control plane instead of a target system: set_stage (move the task into a
// possibly new stage on the board), add_note (note on the task), remember
// (insight straight into the memory), org_chart (query the org chart),
// create_task (subtask/delegation), follow_up (the same for later, #956),
// repeat/repeating/stop_repeating (the same again and again, #957), message (a word to a person, #537) and
// the wiki tools wiki_search/wiki_read/wiki_write/wiki_delete (spec/05).
func (p *actionProxy) controlPlane(ctx context.Context, action string, params json.RawMessage) any {
	switch action {
	case "create_task", "follow_up":
		return p.createTask(ctx, params, action == "follow_up")
	case "repeat", "repeating", "stop_repeating":
		return p.routine(ctx, action, params)
	case "message":
		return p.message(ctx, params)
	case "request_tool":
		// The request for a tool. Every agent may make it — that is why it sits
		// here and not with the meta actions of the registry, which need a
		// scope: an employee who needs software files an application, and for
		// that it needs no personnel clearance.
		var in struct {
			Tool string `json:"tool"`
			Why  string `json:"why"`
		}
		if err := json.Unmarshal(params, &in); err != nil || strings.TrimSpace(in.Tool) == "" {
			return map[string]string{"status": "error", "error": "tool missing"}
		}
		resp, err := p.client.requestTool(ctx, RequestTool{TaskID: p.taskID, Tool: in.Tool, Why: in.Why})
		if err != nil {
			return map[string]string{"status": "error", "error": err.Error()}
		}
		if !resp.OK {
			return map[string]string{"status": "error", "error": resp.Error}
		}
		audit, _ := json.Marshal(map[string]any{"action": "covey:request_tool", "tool": in.Tool})
		_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
		return map[string]any{"status": "ok", "id": resp.ID,
			"hint": "Filed. Nobody will install it during this run — work with what is here, " +
				"or say in your result that the task needs the tool."}

	case "org_chart":
		chart, err := p.client.orgChart(ctx)
		if err != nil {
			return map[string]string{"status": "error", "error": err.Error()}
		}
		audit, _ := json.Marshal(map[string]any{"action": "covey:org_chart"})
		_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
		return map[string]any{"status": "ok", "data": chart}
	case "add_note", "remember":
		var in struct {
			Content string `json:"content"`
			TaskID  string `json:"task_id"`
			Page    string `json:"page"`
		}
		if err := json.Unmarshal(params, &in); err != nil || strings.TrimSpace(in.Content) == "" {
			return map[string]string{"status": "error", "error": "content missing"}
		}
		// remember with a page reference appends to exactly that page. Without a
		// reference the platform has to guess which page is meant — and that is
		// what produces the sentence-titled scatter pages that bloat the wiki
		// (spec/05).
		if action == "remember" && strings.TrimSpace(in.Page) != "" {
			resp, err := p.client.wiki(ctx, RequestWiki{Op: "append", Slug: in.Page, Text: in.Content})
			if err != nil {
				return map[string]string{"status": "error", "error": err.Error()}
			}
			if !resp.OK {
				return map[string]string{"status": "error", "error": resp.Error}
			}
			audit, _ := json.Marshal(map[string]any{"action": "covey:remember", "page": in.Page, "content": in.Content})
			_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
			return map[string]any{"status": "ok", "data": resp.Data}
		}
		taskID := in.TaskID
		if taskID == "" {
			taskID = p.taskID
		}
		scope := "task"
		if action == "remember" {
			scope = "memory"
		}
		if err := p.client.send(TypeNote, Note{TaskID: taskID, Scope: scope, Content: in.Content}); err != nil {
			return map[string]string{"status": "error", "error": err.Error()}
		}
		audit, _ := json.Marshal(map[string]any{"action": "covey:" + action, "scope": scope, "content": in.Content})
		_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
		return map[string]string{"status": "ok", "scope": scope}
	case "report":
		fields, problem := reportFields(params)
		if problem != "" {
			return map[string]string{"status": "error", "error": problem}
		}
		if err := p.client.send(TypeReport, Report{TaskID: p.taskID, Fields: fields}); err != nil {
			return map[string]string{"status": "error", "error": err.Error()}
		}
		audit, _ := json.Marshal(map[string]any{"action": "covey:report", "fields": len(fields)})
		_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
		return map[string]string{"status": "ok", "reported": strconv.Itoa(len(fields))}
	case "set_stage":
		var in struct {
			Stage  string `json:"stage"`
			TaskID string `json:"task_id"`
		}
		if err := json.Unmarshal(params, &in); err != nil || strings.TrimSpace(in.Stage) == "" {
			return map[string]string{"status": "error", "error": "stage missing"}
		}
		taskID := in.TaskID
		if taskID == "" {
			taskID = p.taskID
		}
		if err := p.client.send(TypeSetStage, SetStage{TaskID: taskID, Stage: in.Stage}); err != nil {
			return map[string]string{"status": "error", "error": err.Error()}
		}
		audit, _ := json.Marshal(map[string]any{"action": "covey:set_stage", "stage": in.Stage})
		_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
		return map[string]string{"status": "ok", "stage": in.Stage}
	case "list_targets", "get_agent_config", "create_agent", "set_agent_config",
		"enable_target", "add_egress_host", "work_record", "read_recording", "propose_agent_config", "write_review",
		"create_issue", "start_services", "style_check", "style_apply", "correction", "voice_draft":
		// The meta actions at the registry of the platform: drafting (spec/20)
		// and reviewing (spec/21). Everything is decided in the control
		// plane — scope, guard rails, approvals —, the proxy only carries the
		// request over.
		var in struct {
			Agent       string            `json:"agent"`
			Slug        string            `json:"slug"`
			DisplayName string            `json:"display_name"`
			Runtime     string            `json:"runtime"`
			JobTitle    string            `json:"job_title"`
			Department  string            `json:"department"`
			Supervisor  string            `json:"supervisor"`
			Files       map[string]string `json:"files"`
			System      string            `json:"system"`
			Host        string            `json:"host"`
			Note        string            `json:"note"`
			Task        string            `json:"task"`
			Days        int               `json:"days"`
			Title       string            `json:"title"`
			Rationale   string            `json:"rationale"`
			Body        string            `json:"body"`
			Summary     string            `json:"summary"`
			Findings    []ReviewNote      `json:"findings"`
			Issues      []ReviewNote      `json:"issues"`
			// The compose file of the project (spec/16): the agent reads it in its
			// checkout and sends the CONTENT — the path would not be resolvable
			// for the control plane, it does not look into the sandbox.
			Compose string   `json:"compose"`
			Only    []string `json:"only"`
			// Text as a platform service (style_check, style_apply): the draft
			// travels as text, so that the platform measures it and the gate
			// sees it — a file path would point into a sandbox nobody reads.
			Text     string `json:"text"`
			Material string `json:"material"`
			MaxIter  int    `json:"max_iter"`
			Language string `json:"language"`
			// The correction pair (spec/24): both halves, where the text
			// stands, and who changed it.
			Before string `json:"before"`
			After  string `json:"after"`
			By     string `json:"by"`
			Where  string `json:"where"`
			// A voice draft (#458): a name, what it is for, and either a
			// description in words or the texts to measure.
			Name        string      `json:"name"`
			Purpose     string      `json:"purpose"`
			Description string      `json:"description"`
			Texts       []VoiceText `json:"texts"`
		}
		_ = json.Unmarshal(params, &in)
		resp, err := p.client.hiring(ctx, RequestHiring{
			Op: action, TaskID: p.taskID, Agent: in.Agent, Slug: in.Slug,
			DisplayName: in.DisplayName, Runtime: in.Runtime, JobTitle: in.JobTitle,
			Department: in.Department, Supervisor: in.Supervisor, Files: in.Files,
			System: in.System, Host: in.Host, Note: in.Note,
			Task: in.Task, Days: in.Days, Title: in.Title, Rationale: in.Rationale, Body: in.Body,
			Summary: in.Summary, Findings: in.Findings, Issues: in.Issues,
			Compose: in.Compose, Only: in.Only,
			Text: in.Text, Material: in.Material, MaxIter: in.MaxIter, Language: in.Language,
			Before: in.Before, After: in.After, By: in.By, Where: in.Where,
			VoiceName: in.Name, Purpose: in.Purpose, Description: in.Description, VoiceTexts: in.Texts,
		})
		if err != nil {
			return map[string]string{"status": "error", "error": err.Error()}
		}
		// Before the OK check: the action did not fail, it did not take place.
		// The same answer as for a target-system action, so that the runtime
		// only has to know ONE pattern.
		if resp.Pending {
			return map[string]string{
				"status":          "pending_approval",
				"approval_id":     resp.ApprovalID,
				"correlation_key": resp.CorrelationKey,
			}
		}
		if !resp.OK {
			return map[string]string{"status": "error", "error": resp.Error}
		}
		audit, _ := json.Marshal(map[string]any{"action": "covey:" + action,
			"agent": in.Agent, "slug": in.Slug, "display_name": in.DisplayName,
			"text_chars": len(in.Text)})
		_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
		return map[string]any{"status": "ok", "data": resp.Data}

	case "wiki_search", "wiki_read", "wiki_write", "wiki_append", "wiki_delete":
		var in struct {
			Query string   `json:"query"`
			Slug  string   `json:"slug"`
			Title string   `json:"title"`
			Body  string   `json:"body"`
			Type  string   `json:"type"`
			Tags  []string `json:"tags"`
			Text  string   `json:"text"`
		}
		_ = json.Unmarshal(params, &in)
		op := strings.TrimPrefix(action, "wiki_")
		resp, err := p.client.wiki(ctx, RequestWiki{Op: op, Query: in.Query, Slug: in.Slug,
			Title: in.Title, Body: in.Body, Type: in.Type, Tags: in.Tags, Text: in.Text})
		if err != nil {
			return map[string]string{"status": "error", "error": err.Error()}
		}
		if !resp.OK {
			return map[string]string{"status": "error", "error": resp.Error}
		}
		// The working copy in the home follows along. The wiki is materialised
		// into ~/wiki before every run so the agent can read and edit it with
		// ordinary file tools — but a deletion used to reach only the control
		// plane, and the file stayed. Within the same run the agent then found
		// its own deleted page again through Grep and Read and reported it as
		// "wiki_search still returns hits from a stale index". The index was
		// fine; its own working copy was not.
		if op == "delete" {
			p.removeLocalWikiFile(in.Slug)
		}
		audit, _ := json.Marshal(map[string]any{"action": "covey:" + action, "slug": in.Slug, "query": in.Query})
		_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
		return map[string]any{"status": "ok", "data": resp.Data}
	default:
		return map[string]string{"status": "error", "error": fmt.Sprintf("unknown covey action %q", action)}
	}
}

// handleCreateTask creates a task: without "agent" a subtask of the running
// agent, with "agent" a delegation to the colleague with that slug. Unlike the
// other covey actions it goes through the guard-rails — a task produces work
// and cost, and delegation (subject covey:create_task:foreign) must be
// forbiddable separately.
//
// later is covey/follow_up: a task for the agent itself that starts at "at". A
// verb of its own, so that a daemon that does not know it says so instead of
// starting at once; the guard rail is that of creating a task.
func (p *actionProxy) createTask(ctx context.Context, params json.RawMessage, later bool) any {
	var in struct {
		Title    string `json:"title"`
		Body     string `json:"body"`
		Agent    string `json:"agent"`
		Priority int    `json:"priority"`
		At       string `json:"at"`
	}
	if err := json.Unmarshal(params, &in); err != nil || strings.TrimSpace(in.Title) == "" {
		return map[string]string{"status": "error", "error": "title missing"}
	}
	switch at := strings.TrimSpace(in.At) != ""; {
	case later && !at:
		return map[string]string{"status": "error", "error": `"at" missing: when to come back to it, e.g. "3d" or "2030-01-31T09:00"`}
	case later && strings.TrimSpace(in.Agent) != "":
		return map[string]string{"status": "error", "error": "follow_up is for yourself; for a colleague use create_task"}
	case !later && at:
		return map[string]string{"status": "error", "error": `create_task starts at once; for later use follow_up with the same fields`}
	}
	subject := "covey:create_task"
	if strings.TrimSpace(in.Agent) != "" {
		subject += ":foreign"
	}
	dec, err := p.client.checkAction(ctx, p.taskID, subject, params)
	if err != nil {
		return map[string]string{"status": "error", "error": err.Error()}
	}
	switch dec.Status {
	case "denied":
		return map[string]string{"status": "denied", "reason": dec.Reason}
	case "pending":
		return map[string]string{
			"status":          "pending_approval",
			"approval_id":     dec.ApprovalID,
			"correlation_key": dec.CorrelationKey,
		}
	}

	resp, err := p.client.createTask(ctx, RequestCreateTask{
		TaskID: p.taskID, Agent: in.Agent, Title: in.Title, Body: in.Body, Priority: in.Priority, At: in.At,
		ApprovalID: dec.ApprovalID,
	})
	if err != nil {
		return map[string]string{"status": "error", "error": err.Error()}
	}
	audit, _ := json.Marshal(map[string]any{"action": subject, "params": params,
		"ok": resp.OK, "created_task": resp.TaskID, "agent": resp.Agent, "at": resp.At})
	_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
	if !resp.OK {
		return map[string]string{"status": "error", "error": resp.Error}
	}
	data := map[string]string{"task_id": resp.TaskID, "agent": resp.Agent}
	if resp.Notice != "" {
		data["notice"] = resp.Notice
	}
	if resp.At != "" {
		data["at"] = resp.At
	}
	return map[string]any{"status": "ok", "data": data}
}

// routine is what the agent repeats on its own account (#957): repeat sets one
// up or changes it, repeating lists them, stop_repeating ends one. Only the
// first makes work, so only it is asked of the guard rails, as creating a task.
func (p *actionProxy) routine(ctx context.Context, action string, params json.RawMessage) any {
	fail := func(m string) any { return map[string]string{"status": "error", "error": m} }
	var in struct {
		Title string `json:"title"`
		Body  string `json:"body"`
		Every string `json:"every"`
	}
	if err := json.Unmarshal(params, &in); err != nil && action != "repeating" {
		return fail("the parameters are not JSON")
	}
	req := RequestRoutine{TaskID: p.taskID, Action: "list"}
	if action != "repeating" {
		if strings.TrimSpace(in.Title) == "" {
			return fail("title missing")
		}
		req.Action, req.Title = "stop", in.Title
	}
	if action == "repeat" {
		if strings.TrimSpace(in.Every) == "" {
			return fail(`"every" missing: how often, e.g. "2h", "day 09:00", "mon,thu 09:00" or "month 1 09:00"`)
		}
		dec, err := p.client.checkAction(ctx, p.taskID, "covey:create_task", params)
		if err != nil {
			return fail(err.Error())
		}
		switch dec.Status {
		case "denied":
			return map[string]string{"status": "denied", "reason": dec.Reason}
		case "pending":
			return map[string]string{
				"status":          "pending_approval",
				"approval_id":     dec.ApprovalID,
				"correlation_key": dec.CorrelationKey,
			}
		}
		req.Action, req.Body, req.Every, req.ApprovalID = "set", in.Body, in.Every, dec.ApprovalID
	}
	resp, err := p.client.routine(ctx, req)
	if err != nil {
		return fail(err.Error())
	}
	if action != "repeating" {
		audit, _ := json.Marshal(map[string]any{"action": "covey:" + action, "params": params, "ok": resp.OK})
		_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
	}
	if !resp.OK {
		return fail(resp.Error)
	}
	if resp.Routines == nil {
		resp.Routines = []Routine{}
	}
	return map[string]any{"status": "ok", "data": resp.Routines}
}

// message is covey/message (#537): the agent tells a person of its
// organisation something, in their direct conversation. Like create_task it
// goes through the guard rails first — what an agent tells people is
// governable, per agent and per organisation.
func (p *actionProxy) message(ctx context.Context, params json.RawMessage) any {
	var in struct {
		To    string   `json:"to"`
		Text  string   `json:"text"`
		Files []string `json:"files"`
	}
	if err := json.Unmarshal(params, &in); err != nil || strings.TrimSpace(in.Text) == "" {
		return map[string]string{"status": "error", "error": "text missing"}
	}
	// The files are read before the guard rails are asked: a path that does
	// not exist or a file over the limit is the agent's mistake to correct
	// now, not after an approval it waited for.
	files, err := readMessageFiles(p.client.homeDir, in.Files)
	if err != nil {
		return map[string]string{"status": "error", "error": err.Error()}
	}
	const subject = "covey:message"
	dec, err := p.client.checkAction(ctx, p.taskID, subject, params)
	if err != nil {
		return map[string]string{"status": "error", "error": err.Error()}
	}
	switch dec.Status {
	case "denied":
		return map[string]string{"status": "denied", "reason": dec.Reason}
	case "pending":
		return map[string]string{
			"status":          "pending_approval",
			"approval_id":     dec.ApprovalID,
			"correlation_key": dec.CorrelationKey,
		}
	}
	resp, err := p.client.message(ctx, RequestMessage{TaskID: p.taskID, To: in.To, Text: in.Text, Files: files,
		ApprovalID: dec.ApprovalID})
	if err != nil {
		return map[string]string{"status": "error", "error": err.Error()}
	}
	auditMap := map[string]any{"action": subject, "to": resp.To, "ok": resp.OK,
		"conversation_id": resp.ConversationID, "text": in.Text}
	if len(files) > 0 {
		// The names and sizes, never the bytes: the recording keeps what was
		// sent, the conversation keeps the files.
		var names []string
		for _, f := range files {
			names = append(names, fmt.Sprintf("%s (%d bytes)", f.Name, len(f.Data)))
		}
		auditMap["files"] = names
	}
	audit, _ := json.Marshal(auditMap)
	_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
	if !resp.OK {
		return map[string]string{"status": "error", "error": resp.Error}
	}
	return map[string]any{"status": "ok",
		"data": map[string]string{"to": resp.To, "conversation_id": resp.ConversationID},
		"hint": "Delivered into your conversation with them. Their answer reaches you as a message or a task — " +
			"carry on with your work, do not wait for it in this run."}
}

// readMessageFiles reads the files a covey/message hands over (#586). A path
// is read the way the agent writes it: "~/out/a.png" and "out/a.png" from
// its home, an absolute path as it stands — whatever the sandbox holds is the
// agent's to show, except the pseudo-filesystems (#678). Only regular files, and the limits are checked on the
// sizes before a byte is read, so that a video of a gigabyte is refused
// rather than loaded.
func readMessageFiles(home string, paths []string) ([]MessageFile, error) {
	if len(paths) == 0 {
		return nil, nil
	}
	if len(paths) > MaxMessageFiles {
		return nil, fmt.Errorf("too many files (max. %d per message)", MaxMessageFiles)
	}
	resolved := make([]string, 0, len(paths))
	var total int64
	for _, raw := range paths {
		p := strings.TrimSpace(raw)
		if p == "" {
			return nil, fmt.Errorf("an empty file path")
		}
		switch {
		case p == "~":
			p = home
		case strings.HasPrefix(p, "~/"):
			p = filepath.Join(home, p[2:])
		case !filepath.IsAbs(p):
			p = filepath.Join(home, p)
		}
		// The daemon reads the file, not the agent — and the daemon sees more
		// than the agent's work: the pseudo-filesystems describe the reading
		// process itself, which is exactly what childEnv keeps from a run. So
		// the real target counts, after every symlink, and it is what is read.
		real, err := filepath.EvalSymlinks(p)
		if err != nil {
			return nil, fmt.Errorf("file %s: not found", raw)
		}
		if pseudoFS(real) {
			return nil, fmt.Errorf("file %s: lies under %s, which holds no files of your work", raw, pseudoRoot(real))
		}
		p = real
		info, err := os.Stat(p)
		if err != nil {
			return nil, fmt.Errorf("file %s: not found", raw)
		}
		if !info.Mode().IsRegular() {
			return nil, fmt.Errorf("file %s: not a regular file", raw)
		}
		total += info.Size()
		if total > MaxMessageFileBytes {
			return nil, fmt.Errorf("files too large: max. %d MiB together per message — "+
				"send a smaller rendering, or name the path in your home instead", MaxMessageFileBytes>>20)
		}
		resolved = append(resolved, p)
	}
	out := make([]MessageFile, 0, len(resolved))
	var read int
	for _, p := range resolved {
		data, err := os.ReadFile(p)
		if err != nil {
			return nil, fmt.Errorf("file %s: %v", p, err)
		}
		// Counted again on what was read, not trusted from the stat: a file
		// still being written grows between the two.
		if read += len(data); read > MaxMessageFileBytes {
			return nil, fmt.Errorf("files too large: max. %d MiB together per message", MaxMessageFileBytes>>20)
		}
		out = append(out, MessageFile{Name: filepath.Base(p), Data: data})
	}
	return out, nil
}

// pseudoRoots are the filesystems whose files are generated on read. Their
// "regular files" report size 0 and pass every other check here.
var pseudoRoots = []string{"/proc", "/sys", "/dev"}

func pseudoRoot(p string) string {
	p = filepath.Clean(p)
	for _, root := range pseudoRoots {
		if p == root || strings.HasPrefix(p, root+string(filepath.Separator)) {
			return root
		}
	}
	return ""
}

func pseudoFS(p string) bool { return pseudoRoot(p) != "" }

// actionSubject maps the action onto the guard-rail subject — each plugin knows
// its own special cases that can be governed more sharply (e.g.
// zammad:reply_external). Unknown systems fall back to system:action.
func (p *actionProxy) actionSubject(ctx context.Context, system, action string, params json.RawMessage) string {
	if sys, ok := p.resolveSystem(ctx, system); ok {
		return sys.ActionSubject(action, params)
	}
	return system + ":" + action
}

// resolveSystem finds the target system: first the compiled plugin registry,
// then the manifest plugins brokered by the control plane (custom).
func (p *actionProxy) resolveSystem(ctx context.Context, system string) (target.System, bool) {
	if sys, ok := target.Get(system); ok {
		return sys, true
	}
	return p.client.manifestSystem(ctx, system)
}

// execute runs the action with brokered credentials. Which systems exist is
// decided by the plugin registry (or the manifest) — not by this code.
func (p *actionProxy) execute(ctx context.Context, system, action string, params json.RawMessage) (any, map[string]string, error) {
	sys, ok := p.resolveSystem(ctx, system)
	if !ok {
		return nil, nil, fmt.Errorf("unknown target system %q", system)
	}
	cred, err := p.client.credential(ctx, system, p.taskID)
	if err != nil {
		return nil, nil, err
	}
	// {{secret:<key>}} inside a string parameter (e.g. the text of a browser
	// "type" action, so an agent can fill a login form without a password ever
	// sitting in its own prompt/context) — substituted here, after the model has
	// already committed to the call, before the plugin ever sees the params. A
	// no-op (no RPC) when the params contain no placeholder.
	params, substituted, err := p.substituteSecretsTracked(ctx, params)
	if err != nil {
		return nil, nil, err
	}
	// Workdir for actions that materialize files into the sandbox (e.g. gitlab
	// checkout) — the credential itself stays in the daemon.
	ctx = target.WithWorkdir(ctx, p.client.homeDir)
	// Sub-agent runner: lets a plugin (dev:agent) start a nested runtime run in
	// the project checkout without knowing the daemon.
	ctx = target.WithSubAgent(ctx, p.client.subAgentRunner(p.taskID))
	if cred.ActorSlug != "" {
		ctx = target.WithActor(ctx, target.Actor{Slug: cred.ActorSlug, Name: cred.ActorName, Org: cred.ActorOrg})
	}
	data, err := sys.Execute(ctx, action, params,
		target.Credential{BaseURL: cred.BaseURL, Token: cred.Token, CA: cred.CA, Login: cred.Login})
	return data, substituted, err
}

// secretPlaceholder matches {{secret:<key>}} — key restricted to the charset
// secret keys are created with (PUT /api/v1/agents/{id}/secrets/{key}), so a
// stray "{{" in unrelated text (e.g. a Handlebars-looking snippet an agent
// quotes) can never be mistaken for one.
var secretPlaceholder = regexp.MustCompile(`\{\{secret:([A-Za-z0-9_.-]+)\}\}`)

// substituteSecrets resolves every distinct {{secret:<key>}} placeholder in
// params and replaces it with the real value, JSON-string-escaped so it slots
// back into the surrounding string literal unchanged. Deliberately operates on
// the raw JSON text, not a decoded map: the plugin-specific param struct is
// unknown here, and a placeholder can sit in any string field of it.
//
// This is what keeps a secret like a staging login out of the model's own
// context: the model writes the placeholder into its tool call, this
// substitution happens locally in the sandbox right before execution, and the
// audit log (actionProxy.run) still records the params as the model wrote
// them — with the placeholder, never the value.
func (p *actionProxy) substituteSecrets(ctx context.Context, params json.RawMessage) (json.RawMessage, error) {
	out, _, err := p.substituteSecretsTracked(ctx, params)
	return out, err
}

// substituteSecretsTracked is substituteSecrets that also reports what it
// put in: value → key, so the action's result can be masked again.
func (p *actionProxy) substituteSecretsTracked(ctx context.Context, params json.RawMessage) (json.RawMessage, map[string]string, error) {
	matches := secretPlaceholder.FindAllStringSubmatch(string(params), -1)
	if len(matches) == 0 {
		return params, nil, nil
	}
	values := map[string]string{}
	out := string(params)
	seen := map[string]bool{}
	for _, m := range matches {
		key := m[1]
		if seen[key] {
			continue
		}
		seen[key] = true
		sec, err := p.fetchSecret(ctx, key, p.taskID)
		if err != nil {
			return nil, nil, fmt.Errorf("secret %q: %w", key, err)
		}
		out = strings.ReplaceAll(out, "{{secret:"+key+"}}", jsonStringEscape(sec.Value))
		if sec.Value != "" {
			values[sec.Value] = key
		}
	}
	return json.RawMessage(out), values, nil
}

// maskSecrets puts the placeholder back wherever a substituted value shows
// up in an action's result. Done on the JSON text, as the substitution is:
// the result's shape is the plugin's, and the value can sit in any string of
// it. A result that cannot be marshalled cannot be checked, and is withheld.
func maskSecrets(data any, values map[string]string) any {
	if len(values) == 0 || data == nil {
		return data
	}
	raw, err := json.Marshal(data)
	if err != nil {
		return "action result withheld: it could not be checked for a substituted secret"
	}
	text := string(raw)
	masked := text
	for value, key := range values {
		masked = strings.ReplaceAll(masked, jsonStringEscape(value), "{{secret:"+key+"}}")
	}
	if masked == text {
		return data
	}
	return json.RawMessage(masked)
}

// maskSecretText does the same for plain text, an error message.
func maskSecretText(text string, values map[string]string) string {
	for value, key := range values {
		text = strings.ReplaceAll(text, value, "{{secret:"+key+"}}")
	}
	return text
}

// jsonStringEscape renders s the way it would appear INSIDE a JSON string
// literal (quotes/backslashes/control characters escaped, but without the
// literal's own surrounding quotes — those already sit in params around the
// placeholder).
func jsonStringEscape(s string) string {
	b, _ := json.Marshal(s)
	if len(b) < 2 {
		return ""
	}
	return string(b[1 : len(b)-1])
}

// reportFields reads the parameters of covey/report: a flat object whose
// values become text. Numbers and true/false are taken as written; nested
// objects are refused — a workflow's condition compares a value, and a
// structure would only ever compare unequal.
func reportFields(params json.RawMessage) (map[string]string, string) {
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(params, &raw); err != nil || len(raw) == 0 {
		return nil, "report needs an object of fields, e.g. {\"result\":\"accepted\"}"
	}
	if len(raw) > 32 {
		return nil, "report takes at most 32 fields"
	}
	out := make(map[string]string, len(raw))
	for k, v := range raw {
		if k == "" || len(k) > 64 {
			return nil, "a field name must have 1 to 64 characters"
		}
		var str string
		if t := strings.TrimSpace(string(v)); t == "null" {
			return nil, "field " + k + " is empty; leave it out instead"
		} else if err := json.Unmarshal(v, &str); err == nil {
			out[k] = str
		} else if t := strings.TrimSpace(string(v)); t != "" && t[0] != '{' && t[0] != '[' && t != "null" {
			out[k] = t
		} else {
			return nil, "field " + k + " must be text, a number or true/false"
		}
		if len(out[k]) > 8000 {
			return nil, "field " + k + " is longer than 8000 characters"
		}
	}
	return out, ""
}

// controlPlaneSystem is a target system whose actions the control plane runs
// (internal/teamsapp). Asked structurally, so the daemon needs no list.
type controlPlaneSystem interface {
	RunsInControlPlane() bool
}

func (p *actionProxy) runsInControlPlane(ctx context.Context, system string) bool {
	sys, ok := p.resolveSystem(ctx, system)
	if !ok {
		return false
	}
	cp, ok := sys.(controlPlaneSystem)
	return ok && cp.RunsInControlPlane()
}

func (p *actionProxy) platformAction(ctx context.Context, system, action, subject, approvalID string, params json.RawMessage) any {
	resp, err := p.client.platformAction(ctx, RequestPlatformAction{
		TaskID: p.taskID, System: system, Action: action, Params: params, ApprovalID: approvalID,
	})
	result := map[string]any{"status": "ok", "data": resp.Data}
	switch {
	case err != nil:
		result = map[string]any{"status": "error", "error": err.Error()}
	case !resp.OK:
		result = map[string]any{"status": "error", "error": resp.Error}
	}
	audit, _ := json.Marshal(map[string]any{"action": subject, "params": params, "ok": err == nil && resp.OK})
	_ = p.client.send(TypeEvent, Event{TaskID: p.taskID, Kind: "action", Payload: audit})
	return result
}
