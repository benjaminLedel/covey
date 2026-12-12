package httpapi

import (
	"covey/internal/access"
	"covey/internal/orchestrator"
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
)

// handleSSE streams live events (agent status, backlog, recording, approvals)
// to the admin UI — the "WebSocket/SSE for live updates" from spec/10.
func (s *Server) handleSSE(w http.ResponseWriter, r *http.Request) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		writeErr(w, http.StatusInternalServerError, "streaming not supported")
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")

	// The connection belongs to one organisation — it gets only that one's
	// events (FR-003, finding A). An account without membership subscribes to
	// the empty UUID and thus hears nothing, instead of everything.
	//
	// ?types=chat,task narrows it to those event types (#535). The web reads
	// everything and sends no parameter; the app reads four types and never
	// `recording`, of which a run publishes one per step — unfiltered, those
	// filled its buffer and pushed out the events it came for.
	ch, cancel := s.Orch.Events().Subscribe(principalFrom(r).OrgID, eventTypes(r.URL.Query().Get("types"))...)
	defer cancel()

	keepalive := time.NewTicker(keepaliveEvery(r.URL.Query().Get("keepalive")))
	defer keepalive.Stop()

	// Access per agent (FR-004): under the scoped model an event about an
	// agent the person does not see is not theirs. The levels are read once
	// and again on a roster change and every minute — a grant or a new agent
	// reaches an open stream without a reconnect.
	lv, err := s.levelsFor(r)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, "access cannot be checked")
		return
	}
	refresh := time.NewTicker(time.Minute)
	defer refresh.Stop()
	reload := func() {
		if fresh, err := s.levelsFor(r); err == nil {
			lv = fresh
		}
	}

	fmt.Fprint(w, "event: hello\ndata: {}\n\n")
	flusher.Flush()

	for {
		select {
		case <-r.Context().Done():
			return
		case <-keepalive.C:
			fmt.Fprint(w, ": keepalive\n\n")
			flusher.Flush()
		case <-refresh.C:
			reload()
		case ev := <-ch:
			if ev.Type == "roster" {
				reload()
			}
			if !eventVisible(lv, ev) {
				continue
			}
			raw, err := json.Marshal(ev)
			if err != nil {
				continue
			}
			fmt.Fprintf(w, "event: %s\ndata: %s\n\n", ev.Type, raw)
			flusher.Flush()
		}
	}
}

// eventTypes reads the comma-separated types parameter of /api/v1/events;
// empty means all.
func eventTypes(raw string) []string {
	var out []string
	for _, t := range strings.Split(raw, ",") {
		if t = strings.TrimSpace(t); t != "" {
			out = append(out, t)
		}
	}
	return out
}

// The keepalive's interval. Twenty seconds by default; a client may ask for
// a longer one with ?keepalive=<seconds> (#447). On a phone every write wakes
// the radio from idle and holds it in a high-power state for seconds
// afterwards, so an open, idle app at three pings a minute never let it
// rest. The ceiling stays under the sixty seconds a reverse proxy commonly
// waits before it cuts a silent connection (nginx's proxy_read_timeout);
// the client opens the stream again when it hears nothing for longer.
const (
	keepaliveDefault = 20 * time.Second
	keepaliveMax     = 55 * time.Second
)

func keepaliveEvery(raw string) time.Duration {
	n, err := strconv.Atoi(strings.TrimSpace(raw))
	if err != nil {
		return keepaliveDefault
	}
	d := time.Duration(n) * time.Second
	return min(max(d, keepaliveDefault), keepaliveMax)
}

// eventVisible decides whether a subscriber hears an event (FR-004). An
// event about no agent is the organisation's; an agent's status is metadata;
// its work needs view; its recording what the recording needs.
func eventVisible(lv access.Levels, ev orchestrator.Event) bool {
	// A roster event only says "read again"; the reading is filtered.
	if lv.All(access.Meta) || ev.AgentID == "" || ev.Type == "roster" {
		return true
	}
	id, err := uuid.Parse(ev.AgentID)
	if err != nil {
		return false
	}
	acc := lv.Of(id)
	switch ev.Type {
	case "agent_status":
		return acc.Level >= access.Meta
	case "recording":
		return acc.CanReadRecording(lv.Model)
	}
	return acc.Level >= access.View
}
