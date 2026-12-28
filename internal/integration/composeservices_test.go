package integration

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"covey/internal/backlog"
	"covey/internal/observability"
	"covey/internal/orchestrator"
	"covey/internal/sandbox"
)

/* The agent brings up what its project needs (spec/16, #121).

   That is the half that makes something usable out of the mechanism: a
   typed-up declaration presupposes that someone KNEW BEFORE the run which
   database this project wants. For a QA agent that signs off merge requests in
   several projects, that stops being true from the second project on —
   and the answer was standing in the repository the whole time.

   The whole path is checked: the agent sends the content of the file, the
   control plane reads the subset, asks the organisation's allowlist and
   has the host bring up what is left. */

const composeFile = `services:
  app:
    build: .
  db:
    image: postgres:16
    environment:
      POSTGRES_PASSWORD: test
  forbidden:
    image: attacker/backdoor:latest
`

// addingProvider stands in for a host that can take services while it runs.
type addingProvider struct {
	inner orchestrator.SandboxProvider
	takes time.Duration
	err   error
	asked atomic.Int32
}

func (p *addingProvider) Start(ctx context.Context, spec orchestrator.SandboxSpec) (orchestrator.Sandbox, error) {
	sb, err := p.inner.Start(ctx, spec)
	if err != nil {
		return nil, err
	}
	return &addingSandbox{Sandbox: sb, host: p}, nil
}

type addingSandbox struct {
	orchestrator.Sandbox
	host *addingProvider
}

func (s *addingSandbox) StartServices(_ context.Context, services []sandbox.Service) ([]sandbox.ServiceRun, error) {
	s.host.asked.Add(1)
	time.Sleep(s.host.takes)
	if s.host.err != nil {
		return nil, s.host.err
	}
	runs := make([]sandbox.ServiceRun, 0, len(services))
	for _, svc := range services {
		runs = append(runs, sandbox.ServiceRun{Name: svc.Name, Image: svc.Image, ImageID: "sha256:" + svc.Name})
	}
	return runs, nil
}

func TestTheAgentBringsUpItsProjectsServices(t *testing.T) {
	ctx := context.Background()
	s := newStackWith(t, stackOpts{
		provider: func(homeBase string, log *slog.Logger) orchestrator.SandboxProvider {
			return &addingProvider{inner: &inprocProvider{homeBase: homeBase, log: log}}
		},
	})

	agent := s.newSupportAgent("qa-that-sets-itself-up")
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":   "# QA\n\n## Rolle\nNimmt ab.",
		"ACCESS.md": "- system: covey scope: services:write",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	// The organisation permits Postgres — and nothing else.
	if _, err := s.workplaces.AddServicePattern(ctx, s.orgID, "postgres:*", ""); err != nil {
		t.Fatal(err)
	}

	body, err := json.Marshal(map[string]string{"compose": composeFile})
	if err != nil {
		t.Fatal(err)
	}
	task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Projekt aufsetzen",
		"[mock:action covey/start_services "+string(body)+"]", "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "task done", 40*time.Second, func() bool {
		return s.taskState(task.ID) == backlog.StateDone
	})

	events, err := s.obs.Events(ctx, agent.ID, &task.ID, 0, 500)
	if err != nil {
		t.Fatal(err)
	}
	var payload string
	for _, e := range events {
		if e.Kind == observability.KindService && strings.Contains(string(e.Payload), "compose") {
			payload = string(e.Payload)
		}
	}
	if payload == "" {
		t.Fatal("the agent's request for services was not recorded on the job")
	}
	var got struct {
		Status   string               `json:"status"`
		Source   string               `json:"source"`
		Services []sandbox.ServiceRun `json:"services"`
		Refused  []struct {
			Name  string `json:"name"`
			Image string `json:"image"`
		} `json:"refused"`
	}
	if err := json.Unmarshal([]byte(payload), &got); err != nil {
		t.Fatalf("the event is not readable: %v\n%s", err, payload)
	}

	// The database runs — under the name that the compose file gives it.
	if len(got.Services) != 1 || got.Services[0].Name != "db" || got.Services[0].Image != "postgres:16" {
		t.Fatalf("the database did not come up: %+v", got.Services)
	}
	// The foreign image does not, and that stands there as a refusal instead of
	// vanishing quietly: an agent that does not know that something is missing
	// reports the wrong finding.
	if len(got.Refused) != 1 || got.Refused[0].Name != "forbidden" {
		t.Fatalf("the image outside the allowlist was not refused: %+v", got.Refused)
	}
	if got.Source != "compose" {
		t.Errorf("the recording does not say where the list came from: %+v", got)
	}
}

// TestWithoutTheScopeTheAgentNeitherReadsNorCallsIt: without the scope the action
// does not exist for the agent — and it reads nothing about it either. A
// hinted capability that is then refused is the worst kind (spec/20).
func TestWithoutTheScopeTheAgentNeitherReadsNorCallsIt(t *testing.T) {
	ctx := context.Background()
	s := newStack(t)

	agent := s.newSupportAgent("qa-ohne-scope")
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":   "# QA\n\n## Rolle\nNimmt ab.",
		"ACCESS.md": "- system: covey scope: agents:write",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}

	body, _ := json.Marshal(map[string]string{"compose": composeFile})
	task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Prompt und Aktion",
		"[mock:prompt] [mock:action covey/start_services "+string(body)+"]", "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "task settled", 40*time.Second, func() bool {
		st := s.taskState(task.ID)
		return st == backlog.StateDone || st == backlog.StateFailed
	})
	got, err := s.backlog.Get(ctx, task.ID)
	if err != nil {
		t.Fatal(err)
	}
	result := ""
	if got.Result != nil {
		result = *got.Result
	}
	if strings.Contains(result, "start_services") && !strings.Contains(result, "covey") {
		t.Fatalf("an agent without the scope read about the action:\n%s", kürzen(result))
	}
	// And the action itself is rejected — with the line that would unlock
	// it, because whoever reads this is a person at a config.
	events, _ := s.obs.Events(ctx, agent.ID, &task.ID, 0, 500)
	for _, e := range events {
		if e.Kind == observability.KindService {
			t.Fatalf("services were started without the scope: %s", e.Payload)
		}
	}
}

// An image that takes longer than a request may: the agent is told that it is
// on its way, goes on, and learns how it ended by asking again (#603).
func TestServicesThatTakeLongerThanARequest(t *testing.T) {
	ctx := context.Background()
	run := func(t *testing.T, slug string, failure error) (backlog.Task, []string, int32) {
		host := &addingProvider{takes: 1500 * time.Millisecond, err: failure}
		s := newStackWith(t, stackOpts{
			servicesGrace: 200 * time.Millisecond,
			provider: func(homeBase string, log *slog.Logger) orchestrator.SandboxProvider {
				host.inner = &inprocProvider{homeBase: homeBase, log: log}
				return host
			},
		})
		agent := s.newSupportAgent(slug)
		if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
			"SOUL.md":   "# QA\n\n## Rolle\nNimmt ab.",
			"ACCESS.md": "- system: covey scope: services:write",
		}, &s.adminID); err != nil {
			t.Fatal(err)
		}
		if _, err := s.workplaces.AddServicePattern(ctx, s.orgID, "postgres:*", ""); err != nil {
			t.Fatal(err)
		}
		body, _ := json.Marshal(map[string]string{"compose": composeFile})
		call := "[mock:action covey/start_services " + string(body) + "]"
		// Asked again at once with the same file: nothing is started twice.
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Set the project up",
			call+call+" [mock:sleep 2s] [mock:action covey/start_services {}]", "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		waitFor(t, "task settled", 40*time.Second, func() bool {
			st := s.taskState(task.ID)
			return st == backlog.StateDone || st == backlog.StateFailed
		})
		got, err := s.backlog.Get(ctx, task.ID)
		if err != nil {
			t.Fatal(err)
		}
		events, err := s.obs.Events(ctx, agent.ID, &task.ID, 0, 500)
		if err != nil {
			t.Fatal(err)
		}
		var status []string
		for _, e := range events {
			var p struct{ Status, Source string }
			if e.Kind == observability.KindService && json.Unmarshal(e.Payload, &p) == nil && p.Source == "compose" {
				status = append(status, p.Status)
			}
		}
		return got, status, host.asked.Load()
	}

	t.Run("it comes up", func(t *testing.T) {
		task, status, asked := run(t, "slow-services", nil)
		if task.State != backlog.StateDone || task.Result == nil || strings.Count(*task.Result, "still coming up") != 2 {
			t.Errorf("the agent was not told that they are on their way: %s %v", task.State, task.Result)
		}
		if asked != 1 || len(status) != 1 || status[0] != "started" {
			t.Errorf("host asked %d times, recorded %v", asked, status)
		}
	})
	t.Run("it does not", func(t *testing.T) {
		task, status, asked := run(t, "missing-services", errors.New("no such image postgres:16"))
		if task.State != backlog.StateFailed || task.Error == nil || !strings.Contains(*task.Error, "no such image") {
			t.Errorf("the reason did not reach the agent: %s %v", task.State, task.Error)
		}
		if asked != 1 || len(status) != 1 || status[0] != "failed" {
			t.Errorf("host asked %d times, recorded %v", asked, status)
		}
	})
}
