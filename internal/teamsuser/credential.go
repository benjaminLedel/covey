package teamsuser

import (
	"context"
	"strings"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/orchestrator"
)

// Microsoft 365 as the person who wrote (#737). An agent that acts as the
// person (it holds teamsuser) gets, for the task a Teams message started,
// the writer's delegated token for the m365 plugin instead of the stored
// m365_token: their mailbox, their calendar, their files, within their own
// rights. The refresh token stays here; only the short-lived access token
// travels, like every other brokered credential.

// delegatedSystems are the target systems a person's token stands in for.
// The m365 plugin takes a token without colons as a ready-made bearer token
// and the address in m365_url as the mailbox it works in.
var delegatedSystems = map[string]bool{"m365": true}

// PersonCredential answers the broker (orchestrator.PersonCredentials).
func (s *Service) PersonCredential(ctx context.Context, agent agents.Agent, taskID uuid.UUID, system string) (*orchestrator.PersonCred, bool, error) {
	if s == nil || !delegatedSystems[system] || s.Bots == nil || s.Bots.ActsAsPerson == nil || !s.Bots.ActsAsPerson(ctx, agent) {
		return nil, false, nil
	}
	bot, oid, ok, err := s.taskPerson(ctx, agent.OrgID, taskID)
	if err != nil {
		return nil, true, err
	}
	if !ok {
		// A run no Teams message started: no person's token. The broker
		// goes on to the agent's own secret, uncached, so the next task
		// in the same sandbox asks again.
		return nil, true, nil
	}
	tok, err := s.personToken(ctx, agent.OrgID, bot, oid)
	if err != nil {
		return nil, true, err
	}
	var upn string
	if err := s.Pool.QueryRow(ctx, `SELECT ms_user FROM teamsuser_people WHERE bot_id = $1 AND oid = $2`, bot, oid).Scan(&upn); err != nil || upn == "" {
		return nil, true, ErrNoPerson
	}
	base := upn
	if g := strings.TrimSuffix(strings.TrimRight(strings.TrimSpace(s.GraphBase), "/"), "/v1.0"); g != "" {
		base += " graph=" + g
	}
	return &orchestrator.PersonCred{Token: tok, BaseURL: base, Who: upn}, true, nil
}
