package httpapi

import (
	"context"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/chat"
)

// followupTimeout: a suggestion that comes later than this comes after the
// person has begun to write.
const followupTimeout = 20 * time.Second

/* suggestNext writes what the person might send next beside the agent's last
 * word (#933), in the background: the message is there already and does not
 * wait for it. email is the person's, for who the colleague is talking to.
 *
 * Only in a direct conversation — in a group a plain message would not say
 * whom it is for — and only with the triage on, which is the organisation's
 * leave to have a model read along. Without a model there are none. */
func (s *Server) suggestNext(ctx context.Context, convID, agentID uuid.UUID, email string) {
	if s.Chat == nil {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), followupTimeout)
		defer cancel()
		if err := s.writeFollowups(ctx, convID, agentID, email); err != nil && ctx.Err() == nil {
			s.Log.Debug("chat: no suggestions", "agent", agentID, "err", err)
		}
	}()
}

func (s *Server) writeFollowups(ctx context.Context, convID, agentID uuid.UUID, email string) error {
	conv, err := s.Chat.Get(ctx, convID)
	if err != nil || conv.Kind != chat.KindDirect {
		return err
	}
	if mode, err := s.Chat.Mode(ctx, conv.OrgID); err != nil || mode != chat.TriageOn {
		return err
	}
	msgs, err := s.Chat.Page(ctx, convID, nil, triageKontext)
	if err != nil || len(msgs) == 0 {
		return err
	}
	last := msgs[len(msgs)-1]
	/* What asks has its own answers, or none that can be guessed; a question
	   back from a run ends in a question mark. */
	if !last.By(chat.Agent(agentID)) || len(last.Suggestions) > 0 || last.Kind == chat.MessageQuestion ||
		strings.HasSuffix(strings.TrimSpace(last.Text), "?") {
		return nil
	}
	provider, err := s.resolveOrgLLM(ctx, conv.OrgID)
	if err != nil {
		return nil // no model, no suggestions
	}
	said := make([]chat.Beitrag, 0, len(msgs))
	for _, m := range msgs {
		said = append(said, beitrag(m, agentID))
	}
	list, err := chat.Followups(ctx, provider, chat.Rahmen{
		Rolle: s.rolleVon(ctx, agentID), Seele: s.seeleVon(ctx, agentID),
		Gegenueber: s.gegenueberVon(ctx, conv.OrgID, email),
	}, said)
	if err != nil {
		return err
	}
	if set, err := s.Chat.Suggest(ctx, last.ID, list); err != nil || !set {
		return err
	}
	s.chatEreignis(conv.OrgID, agentID, convID, "suggested", nil)
	return nil
}
