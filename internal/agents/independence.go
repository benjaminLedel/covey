package agents

import (
	"context"
	"slices"

	"github.com/google/uuid"
)

// How independently an agent works (#1060): how much it decides by itself
// before it asks a person. The empty one is the default, asking when in doubt,
// and adds nothing to the prompt.
const (
	IndependenceAsk     = "ask"
	IndependenceDefault = ""
	IndependenceDecide  = "decide"
	IndependenceCarry   = "carry"
)

// IndependenceLevels are the positions of the slider, from asking the most to
// asking the least.
var IndependenceLevels = []string{IndependenceAsk, IndependenceDefault, IndependenceDecide, IndependenceCarry}

func ValidIndependence(level string) bool { return slices.Contains(IndependenceLevels, level) }

// independenceLimits stands under every level: the level is about questions
// and widens nothing. The control plane enforces that; the sentence keeps an
// agent from trying.
const independenceLimits = `

This is about questions only. Approvals, limits and access are the platform's
and stay as they are: where one is needed, ask for it, and never look for a way
around it. A rule in your own instructions above that is more specific wins.`

// IndependenceSection is what the level adds to the prompt at dispatch, so a
// change applies from the next run on. Empty for the default.
func IndependenceSection(level string) string {
	const head = "## How independently you work\n\n"
	const report = `
Say in your result, in a line each, what you decided without asking and why, so
that a person can correct it.`
	switch level {
	case IndependenceAsk:
		return head + `You ask early. Before a decision that neither your task nor your instructions
settle, ask the person and wait for the answer, also where one choice seems the
better one. Name the choices and the one you would take. Put everything you need
to know into one question instead of asking several times.` + independenceLimits
	case IndependenceDecide:
		return head + `You decide by yourself. Where one choice is the obvious one, take it and go on:
which branch, which wording, which order, which of two equal ways. Look up what
you can find out yourself instead of asking for it. Ask only where a mistake is
hard to undo or the task contradicts itself, and do first what does not depend
on the answer.
` + report + independenceLimits
	case IndependenceCarry:
		return head + `You carry the work through. Do not ask for confirmation, preferences or details:
take the most sensible choice, prefer one that can be undone, and go on to the
end of the task. Ask only when you cannot go on at all, because something is
missing that only a person can give.
` + report + independenceLimits
	}
	return ""
}

// SetIndependence sets how much the agent decides by itself.
func (r *Registry) SetIndependence(ctx context.Context, id uuid.UUID, level string) error {
	tag, err := r.pool.Exec(ctx, "UPDATE agents SET independence=$2, updated_at=now() WHERE id=$1", id, level)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}
