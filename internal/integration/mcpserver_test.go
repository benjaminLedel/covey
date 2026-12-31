package integration

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/backlog"
)

// mcpPost sends one JSON-RPC message with a key.
func mcpPost(t *testing.T, s *stack, token, method string, params any) map[string]any {
	t.Helper()
	resp := bearer(t, s, token, http.MethodPost, "/api/v1/mcp",
		map[string]any{"jsonrpc": "2.0", "id": 7, "method": method, "params": params})
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("%s: HTTP %d", method, resp.StatusCode)
	}
	var out map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		t.Fatal(err)
	}
	if out["id"] != float64(7) {
		t.Fatalf("%s: the answer belongs to no request: %v", method, out)
	}
	return out
}

// mcpUse calls a tool and returns its text and whether it failed.
func mcpUse(t *testing.T, s *stack, token, tool string, args map[string]any) (string, bool) {
	t.Helper()
	out := mcpPost(t, s, token, "tools/call", map[string]any{"name": tool, "arguments": args})
	res, ok := out["result"].(map[string]any)
	if !ok {
		t.Fatalf("%s: no result: %v", tool, out)
	}
	return res["content"].([]any)[0].(map[string]any)["text"].(string), res["isError"].(bool)
}

func mcpOK(t *testing.T, s *stack, token, tool string, args map[string]any) map[string]any {
	t.Helper()
	text, failed := mcpUse(t, s, token, tool, args)
	if failed {
		t.Fatalf("%s: %s", tool, text)
	}
	var out map[string]any
	if err := json.Unmarshal([]byte(text), &out); err != nil {
		t.Fatal(err)
	}
	return out
}

func handoverKey(t *testing.T, c *apiClient) (token, id string) {
	t.Helper()
	out := c.expect(http.MethodPost, "/api/v1/auth/api-keys",
		map[string]any{"name": "Editor", "scope": "handover"}, http.StatusCreated)
	if out["scope"] != "handover" {
		t.Fatalf("the key does not say what it is for: %v", out)
	}
	return out["token"].(string), out["id"].(string)
}

// #1038: from handing over to the question, the answer and the result.
func TestATaskIsHandedOverOverMCP(t *testing.T) {
	s := newStack(t)
	agent := s.newSupportAgent("ada")
	admin := login(t, s, "admin@test.local", "admin-passwort")
	token, _ := handoverKey(t, admin)

	hello := mcpPost(t, s, token, "initialize", map[string]any{"protocolVersion": "2025-06-18"})["result"].(map[string]any)
	if hello["protocolVersion"] != "2025-06-18" || hello["capabilities"].(map[string]any)["tools"] == nil {
		t.Fatalf("handshake: %v", hello)
	}
	note := bearer(t, s, token, http.MethodPost, "/api/v1/mcp", map[string]any{"jsonrpc": "2.0", "method": "notifications/initialized"})
	note.Body.Close()
	if note.StatusCode != http.StatusAccepted {
		t.Fatalf("a notification is accepted and not answered: HTTP %d", note.StatusCode)
	}
	if n := len(mcpPost(t, s, token, "tools/list", nil)["result"].(map[string]any)["tools"].([]any)); n != 4 {
		t.Fatalf("%d tools", n)
	}

	list := mcpOK(t, s, token, "list_agents", nil)["agents"].([]any)
	if len(list) != 1 || list[0].(map[string]any)["slug"] != "ada" {
		t.Fatalf("the agents one may give work to: %v", list)
	}

	given := mcpOK(t, s, token, "hand_over", map[string]any{
		"agent": "ada", "title": "Add the tests", "shared_folder": "project",
		"task": "Add the missing tests.\n[mock:block key=which question=Which package first?]",
	})["handed_over"].(map[string]any)
	id := uuid.MustParse(given["id"].(string))
	stored, err := s.backlog.Get(context.Background(), id)
	if err != nil {
		t.Fatal(err)
	}
	if stored.AgentID != agent.ID || stored.RequestedBy == nil || *stored.RequestedBy != s.adminID {
		t.Fatalf("the task belongs to the wrong agent or person: %+v", stored)
	}
	if !strings.Contains(stored.Body, "~/shared/project") {
		t.Fatalf("the shared folder is not named: %q", stored.Body)
	}

	waitFor(t, "the agent asks", 40*time.Second, func() bool { return s.taskState(id) == backlog.StateBlocked })
	asked := mcpOK(t, s, token, "check_task", map[string]any{"task_id": id.String()})
	if asked["waiting_for"] != "answer" || !strings.Contains(asked["question"].(string), "Which package first?") {
		t.Fatalf("the question does not come through: %v", asked)
	}
	if latest := mcpOK(t, s, token, "check_task", nil)["tasks"].([]any); len(latest) != 1 {
		t.Fatalf("the latest tasks: %v", latest)
	}

	answered := mcpOK(t, s, token, "answer_agent", map[string]any{"task_id": id.String(), "answer": "The small one."})
	if answered["agent_goes_on"] != true {
		t.Fatalf("the answer woke nobody: %v", answered)
	}
	waitFor(t, "the task goes on", 40*time.Second, func() bool { return s.taskState(id) != backlog.StateBlocked })

	// The trail names the task and the answer, and not the endpoint.
	var tasks, replies, endpoint int
	if err := s.pool.QueryRow(context.Background(), `SELECT
		count(*) FILTER (WHERE path LIKE '%/tasks'), count(*) FILTER (WHERE path LIKE '%/reply'),
		count(*) FILTER (WHERE path = '/api/v1/mcp') FROM audit_log WHERE method = 'POST'`).Scan(&tasks, &replies, &endpoint); err != nil {
		t.Fatal(err)
	}
	if tasks != 1 || replies != 1 || endpoint != 0 {
		t.Fatalf("audit trail: %d tasks, %d replies, %d endpoint calls", tasks, replies, endpoint)
	}
}

// A key for handing over opens one route, before and after a rotation.
func TestAHandoverKeyOpensNothingElse(t *testing.T) {
	s := newStack(t)
	agent := s.newSupportAgent("ada")
	admin := login(t, s, "admin@test.local", "admin-passwort")
	token, id := handoverKey(t, admin)

	closed := func(token string) {
		t.Helper()
		for _, c := range []struct{ method, path string }{
			{http.MethodGet, "/api/v1/agents"},
			{http.MethodGet, "/api/v1/auth/me"},
			{http.MethodGet, "/api/v1/tasks"},
			{http.MethodPost, "/api/v1/agents/" + agent.ID.String() + "/tasks"},
			{http.MethodPost, "/api/v1/agents/" + agent.ID.String() + "/kill"},
			{http.MethodPost, "/api/v1/auth/api-keys"},
		} {
			resp := bearer(t, s, token, c.method, c.path, map[string]any{"title": "x", "name": "x"})
			resp.Body.Close()
			if resp.StatusCode != http.StatusForbidden {
				t.Errorf("%s %s: HTTP %d", c.method, c.path, resp.StatusCode)
			}
		}
		if _, failed := mcpUse(t, s, token, "list_agents", nil); failed {
			t.Error("the one route it is for is closed")
		}
	}
	closed(token)
	rotated := admin.expect(http.MethodPost, "/api/v1/auth/api-keys/"+id+"/rotate", nil, http.StatusCreated)
	closed(rotated["token"].(string))

	admin.expect(http.MethodPost, "/api/v1/auth/api-keys", map[string]any{"name": "x", "scope": "everything"}, http.StatusBadRequest)
	// The browser's cookie is no way in.
	admin.expect(http.MethodPost, "/api/v1/mcp", map[string]any{"jsonrpc": "2.0", "id": 1, "method": "ping"}, http.StatusForbidden)
}

// The tools show and answer the caller's own tasks, give work where the seat
// may, and say what is wrong in words.
func TestMCPToolsStayWithTheCaller(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("ada")
	s.mitglied(t, "auditor@test.local", "Auditor", "auditor", "auditor-passwort")
	token, _ := handoverKey(t, login(t, s, "admin@test.local", "admin-passwort"))
	reader, _ := handoverKey(t, login(t, s, "auditor@test.local", "auditor-passwort"))

	foreign, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Somebody else's", "secret text", "manual", 5)
	if err != nil {
		t.Fatal(err)
	}
	refused := func(token, tool string, args map[string]any, want string) {
		t.Helper()
		if text, failed := mcpUse(t, s, token, tool, args); !failed || !strings.Contains(text, want) {
			t.Errorf("%s %v: failed=%v %q", tool, args, failed, text)
		}
	}
	refused(token, "check_task", map[string]any{"task_id": foreign.ID.String()}, "no such task")
	refused(token, "answer_agent", map[string]any{"task_id": foreign.ID.String(), "answer": "x"}, "no such task")
	refused(token, "check_task", map[string]any{"task_id": uuid.NewString()}, "no such task")
	if tasks := mcpOK(t, s, token, "check_task", nil)["tasks"].([]any); len(tasks) != 0 {
		t.Errorf("somebody else's task is listed: %v", tasks)
	}

	// The auditor reads agents and gives them no work, here as everywhere.
	if list := mcpOK(t, s, reader, "list_agents", nil)["agents"].([]any); len(list) != 0 {
		t.Errorf("the auditor may give no work: %v", list)
	}
	refused(reader, "hand_over", map[string]any{"agent": agent.ID.String(), "title": "x", "task": "x"}, "there is no agent")

	refused(token, "hand_over", map[string]any{"agent": "nobody", "title": "x", "task": "x"}, "there is no agent")
	refused(token, "hand_over", map[string]any{"agent": "ada", "title": "x", "task": "x", "shared_folder": "../x"}, "not a path")
	refused(token, "hand_over", map[string]any{"agent": "ada", "title": "x", "task": "x", "path": "/x"}, "unknown field")

	if err := s.registry.SetKilled(ctx, agent.ID, true); err != nil {
		t.Fatal(err)
	}
	refused(token, "hand_over", map[string]any{"agent": "ada", "title": "x", "task": "x"}, "stopped")

	if out := mcpPost(t, s, token, "resources/list", nil); out["error"] == nil {
		t.Errorf("an unknown method: %v", out)
	}
}
