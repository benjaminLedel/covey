package orchestrator

import (
	"context"
	"strings"

	"github.com/benjaminLedel/covey-plugin-sdk/target"
	"github.com/google/uuid"
)

// itemWatermark is the watermark a heartbeat run leaves behind when its
// plugin signs item by item (target.ItemSigner, #764).
//
// fired is the state the heartbeat fired on, prior the watermark before that
// firing (what earlier runs had handled), after the state now. An item counts
// as worked on when its entry moved between fired and after: the run wrote to
// it, so after's entry goes into the watermark. An item whose entry did not
// move was left alone — it keeps the entry prior had for it, if any, so
// whatever made it new before the firing still makes it new; without one it
// stays out of the watermark, and the next tick wakes the agent for it. An
// item that only arrived during the run stays out for the same reason.
//
// Taking after whole, as for a signature that is one piece, read "the agent
// wrote something" as "the agent has seen everything waiting now": a run that
// stopped after five of twelve cases marked the other seven as handled.
//
// Both fired and prior stay fixed for the run chain, so a continuation's
// refresh sees the changes of every segment so far, not only its own.
//
// ok is false when one of the three is not a list of items; the caller then
// advances to after as before.
func itemWatermark(fired, prior, after string) (string, bool) {
	firedEntries, ok1 := target.WorkEntries(fired)
	priorEntries, ok2 := target.WorkEntries(prior)
	afterEntries, ok3 := target.WorkEntries(after)
	if !ok1 || !ok2 || !ok3 {
		return "", false
	}
	firedAt := make(map[string]string, len(firedEntries))
	for _, e := range firedEntries {
		firedAt[e.Key] = e.Version
	}
	priorAt := make(map[string]string, len(priorEntries))
	for _, e := range priorEntries {
		priorAt[e.Key] = e.Version
	}
	var kept []target.WorkEntry
	for _, e := range afterEntries {
		was, seen := firedAt[e.Key]
		switch {
		case seen && was != e.Version:
			kept = append(kept, e)
		case seen:
			if v, ok := priorAt[e.Key]; ok {
				kept = append(kept, target.WorkEntry{Key: e.Key, Version: v})
			}
		}
	}
	return target.WorkSignature(kept), true
}

// advancedWatermark is what a successful heartbeat run advances its watermark
// to, given the state after the run: item by item where the plugin signs that
// way and the firing state is known, the whole state otherwise.
func (o *Orchestrator) advancedWatermark(ctx context.Context, agentID, orgID uuid.UUID, name, condition, after string) string {
	var fired, prior string
	if err := o.Pool.QueryRow(ctx,
		"SELECT fired_work_sig, prior_work_sig FROM agent_heartbeats WHERE agent_id=$1 AND name=$2",
		agentID, name).Scan(&fired, &prior); err != nil || fired == "" {
		return after
	}
	system, _, _ := strings.Cut(condition, ":")
	sys, err := o.system(ctx, orgID, system)
	if err != nil || !target.SignsItems(sys) {
		return after
	}
	w, ok := itemWatermark(fired, prior, after)
	if !ok {
		return after
	}
	if w != after {
		o.Log.Info("heartbeat watermark advanced only for the items the run worked on",
			"agent", agentID, "name", name, "system", condition)
	}
	return w
}

// rememberFiredSignature records what a heartbeat is about to fire on: the
// comparison value for the next tick (as before), and the two states the
// refresh after the run works from. A firing without a signature clears
// them, so a refresh cannot work from an older firing's state.
func (o *Orchestrator) rememberFiredSignature(ctx context.Context, agentID uuid.UUID, name, sig, prior string) {
	var err error
	if sig == "" {
		_, err = o.Pool.Exec(ctx,
			"UPDATE agent_heartbeats SET fired_work_sig='', prior_work_sig='' WHERE agent_id=$1 AND name=$2",
			agentID, name)
	} else {
		_, err = o.Pool.Exec(ctx,
			"UPDATE agent_heartbeats SET last_work_sig=$3, fired_work_sig=$3, prior_work_sig=$4 WHERE agent_id=$1 AND name=$2",
			agentID, name, sig, prior)
	}
	if err != nil {
		o.Log.Warn("record heartbeat firing signature", "agent", agentID, "name", name, "err", err)
	}
}
