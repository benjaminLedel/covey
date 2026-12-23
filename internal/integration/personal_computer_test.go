package integration

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/access"
	"covey/internal/orchestrator"
	"covey/internal/runner"
)

// A person's own computer (#885) carries what its owner put there, and nothing
// reaches it any other way: not the scheduler, not a colleague, not an agent
// whose owner lost it, not after the organisation said no.
func TestAPersonalComputerCarriesOnlyWhatItsOwnerPutThere(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the fake binary is a shell script")
	}
	ctx := context.Background()
	dir := t.TempDir()
	s, pool, _ := remoteStack(t, dir)
	pool.Personal = s.runners.IsPersonal
	var gone atomic.Int32
	pool.RunnerGone = func(uuid.UUID, uuid.UUID) { gone.Add(1) }
	pool.Placement = s.runners.Placement(access.NewStore(s.pool))
	s.mitglied(t, "ada@example.org", "Ada", "agent_owner", "ada-passwort")
	s.mitglied(t, "bo@example.org", "Bo", "agent_owner", "bo-passwort")
	admin := login(t, s, "admin@test.local", "admin-passwort")
	ada, bo := login(t, s, "ada@example.org", "ada-passwort"), login(t, s, "bo@example.org", "bo-passwort")

	// On from the start (#922), and an administrator can switch it off.
	admin.expect(http.MethodPut, "/api/v1/org/access", map[string]any{"personal_computers": false}, http.StatusOK)
	ada.expect(http.MethodPost, "/api/v1/me/computers", map[string]string{"name": "Laptop"}, http.StatusForbidden)
	admin.expect(http.MethodPut, "/api/v1/org/access", map[string]any{"personal_computers": true}, http.StatusOK)
	made := ada.expect(http.MethodPost, "/api/v1/me/computers", map[string]string{"name": "Laptop"}, http.StatusCreated)
	id, token := uuid.MustParse(made["id"].(string)), made["token"].(string)

	agent, other := s.newSupportAgent("mine"), s.newSupportAgent("other")
	folder := filepath.Join(dir, "Angebote, 2026")
	if err := os.Mkdir(folder, 0o755); err != nil {
		t.Fatal(err)
	}
	node := runner.NewNode(id, s.orgID, &runner.Docker{
		RunnerID: id, Image: "covey-sandbox:test", DataDir: filepath.Join(dir, "laptop"), DockerBin: fakeDocker(t, dir),
		Takes: func(a uuid.UUID) bool { return a == agent.ID },
		Shares: func(uuid.UUID) []runner.Share {
			return []runner.Share{{Name: "Angebote", Path: folder, ReadOnly: true}}
		},
	}, slog.Default())
	t.Cleanup(node.Close)
	runCtx, cancel := context.WithCancel(ctx)
	t.Cleanup(cancel)
	go func() { _ = runner.RunNode(runCtx, node, s.http.URL, token, 200*time.Millisecond) }()
	waitFor(t, "the computer has connected", 15*time.Second, func() bool { return pool.LiveFor(s.orgID)[id].Connected })

	start := func(a uuid.UUID) error {
		sb, err := pool.Start(ctx, orchestrator.SandboxSpec{AgentID: a, OrgID: s.orgID})
		if err == nil {
			_ = sb.Stop(ctx)
		}
		return err
	}
	if err := start(agent.ID); !errors.Is(err, runner.ErrNoRunner) {
		t.Fatalf("an agent nobody put there: %v", err)
	}

	host := "/api/v1/agents/" + agent.ID.String() + "/host"
	bo.expect(http.MethodPut, host, map[string]any{"computer_id": id}, http.StatusNotFound)
	bo.expect(http.MethodDelete, "/api/v1/me/computers/"+id.String(), nil, http.StatusNotFound)
	if got := ada.expect(http.MethodPut, host, map[string]any{"computer_id": id}, http.StatusOK); got["mine"] != true {
		t.Errorf("placed: %v", got)
	}
	// The list marks it, for everybody who sees the agent, and nobody else (#905).
	for who, c := range map[string]*apiClient{"its owner": ada, "a colleague": bo} {
		for _, a := range c.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK) {
			h, _ := a["host"].(map[string]any)
			if a["id"] != agent.ID.String() {
				if h != nil {
					t.Errorf("%s sees a host on %v", who, a["slug"])
				}
				continue
			}
			if h["name"] != "Laptop" || h["connected"] != true || h["mine"] != (who == "its owner") {
				t.Errorf("%s sees %v", who, h)
			}
		}
	}
	if err := start(agent.ID); err != nil {
		t.Fatalf("placed by its owner: %v", err)
	}
	raw, err := os.ReadFile(filepath.Join(dir, "args"))
	if err != nil {
		t.Fatal(err)
	}
	if want := `--mount type=bind,"source=` + folder + `",target=/home/agent/shared/Angebote,readonly`; !strings.Contains(string(raw), want) {
		t.Errorf("the folder is not mounted as said: %s", raw)
	}

	// The control plane says yes, the computer still says no.
	ada.expect(http.MethodPut, "/api/v1/agents/"+other.ID.String()+"/host", map[string]any{"computer_id": id}, http.StatusOK)
	if err := start(other.ID); err == nil || !strings.Contains(err.Error(), "does not carry this agent") {
		t.Errorf("an agent the computer was not told about: %v", err)
	}

	// The owner is no longer responsible for agents.
	if _, err := s.pool.Exec(ctx, `UPDATE humans SET role='member' WHERE email='ada@example.org'`); err != nil {
		t.Fatal(err)
	}
	if err := start(agent.ID); !errors.Is(err, runner.ErrNoRunner) {
		t.Errorf("its owner lost the agent: %v", err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE humans SET role='agent_owner' WHERE email='ada@example.org'`); err != nil {
		t.Fatal(err)
	}
	admin.expect(http.MethodPut, "/api/v1/org/access", map[string]any{"personal_computers": false}, http.StatusOK)
	if err := start(agent.ID); !errors.Is(err, runner.ErrNoRunner) {
		t.Errorf("switched off: %v", err)
	}

	// The list of runners says whose it is, and its going to sleep is nobody's
	// outage (#935).
	for _, r := range admin.expectList(http.MethodGet, "/api/v1/runners", nil, http.StatusOK) {
		if r["id"] == id.String() && r["owner_name"] != "Ada" {
			t.Errorf("whose computer: %v", r["owner_name"])
		}
	}
	cancel()
	waitFor(t, "the computer has gone", 15*time.Second, func() bool { return !pool.LiveFor(s.orgID)[id].Connected })
	time.Sleep(100 * time.Millisecond)
	if n := gone.Load(); n != 0 {
		t.Errorf("reported as gone %d times", n)
	}

	ada.expect(http.MethodDelete, "/api/v1/me/computers/"+id.String(), nil, http.StatusOK)
	if got := ada.expect(http.MethodGet, host, nil, http.StatusOK); got["computer"] != nil {
		t.Errorf("still placed on a computer that is gone: %v", got)
	}
}

// What reached an agent's home a moment ago goes with it when it moves (#937):
// it is in the store when the move is answered, not three seconds later, when
// the computer may be gone.
func TestAnAgentMovesWithWhatWasJustWritten(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the fake binary is a shell script")
	}
	ctx := context.Background()
	s, _, _, _, runnerID := filesStack(t, t.TempDir())
	agent := s.newSupportAgent("mover")
	if _, err := s.pool.Exec(ctx, `UPDATE runners SET owner_id = $1 WHERE id = $2`, s.adminID, runnerID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE agents SET host_runner_id = $1 WHERE id = $2`, runnerID, agent.ID); err != nil {
		t.Fatal(err)
	}
	files, err := s.orch.AgentFiles(agent.ID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := files.Write("shared/Plans/plan.md", strings.NewReader("a plan")); err != nil {
		t.Fatal(err)
	}
	if snap, _ := s.runners.LatestSnapshot(ctx, agent.ID); snap.ManifestHash != "" {
		t.Fatal("secured already: the test proves nothing")
	}
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPut, "/api/v1/agents/"+agent.ID.String()+"/host", map[string]any{"computer_id": nil}, http.StatusOK)

	// The computer goes at once; what the store holds is all there is now.
	s.cancelRunner()
	waitFor(t, "the file is read from the store", 10*time.Second, func() bool {
		tree, err := s.orch.AgentFiles(agent.ID)
		if err != nil {
			return false
		}
		l, err := tree.List("shared/Plans")
		return err == nil && len(l.Entries) == 1 && l.Entries[0].Name == "plan.md"
	})
}
