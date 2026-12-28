package httpapi

import (
	"context"
	"time"

	"github.com/google/uuid"

	"covey/internal/chat"
)

// followupTimeout: a suggestion that comes later than this comes after the
// person has begun to write.
const followupTimeout = 20 * time.Second

// followupRetry: how long a message whose turn failed is left alone. Opening
// the conversation asks again, and a client does that every few seconds.
const followupRetry = 5 * time.Minute

// followupAge: an older last word is a matter that is over.
const followupAge = 14 * 24 * time.Hour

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
		if err := s.writeFollowups(ctx, convID, agentID, email); err != nil {
			s.Log.Warn("chat: no suggestions", "agent", agentID, "err", err)
		}
	}()
}

// suggestOnOpen does the same when somebody opens a conversation whose last
// word has none yet (#946): it is older than the suggestions, or the turn
// failed then. msgs is the end of the conversation, oldest first.
func (s *Server) suggestOnOpen(ctx context.Context, convID, agentID uuid.UUID, email string, msgs []chat.Message) {
	if n := len(msgs); n > 0 && s.wantsFollowups(msgs, agentID) && time.Since(msgs[n-1].CreatedAt) < followupAge {
		s.suggestNext(ctx, convID, agentID, email)
	}
}

// wantsFollowups: the agent has the last word, nobody has thought about it
// yet, and it was not said in a call. A proposal is decided on its card.
func (s *Server) wantsFollowups(msgs []chat.Message, agentID uuid.UUID) bool {
	n := len(msgs)
	if n == 0 || (n > 1 && chat.SaidInCall(msgs[n-2])) {
		return false
	}
	last := msgs[n-1]
	if !last.By(chat.Agent(agentID)) || chat.Suggested(last) {
		return false
	}
	if last.Meta[chat.MetaBrowser] != "" || last.Meta[chat.MetaLogin] != "" || last.Meta[chat.MetaDetails] != "" || last.Meta[chat.MetaConnect] != "" {
		return false // the way on is a step to do, not a sentence to send
	}
	switch last.Kind {
	case chat.MessageText, chat.MessageResult, chat.MessageError, chat.MessageQuestion:
	default:
		return false
	}
	at, tried := s.followupTried.Load(last.ID)
	return !tried || time.Since(at.(time.Time)) > followupRetry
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
	if err != nil || !s.wantsFollowups(msgs, agentID) {
		return err
	}
	last := msgs[len(msgs)-1]
	provider, err := s.resolveOrgLLM(ctx, conv.OrgID)
	if err != nil {
		return nil // no model, no suggestions
	}
	// Taken before the turn, so that two who open it at once ask once; what
	// succeeded stands in the message itself and needs no note here.
	now := time.Now()
	if at, taken := s.followupTried.Swap(last.ID, now); taken && now.Sub(at.(time.Time)) < followupRetry {
		return nil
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
	set, err := s.Chat.Suggest(ctx, last.ID, list)
	if err != nil {
		return err
	}
	s.followupTried.Delete(last.ID)
	if set && len(list) > 0 {
		s.chatEreignis(conv.OrgID, agentID, convID, "suggested", nil)
	}
	return nil
}
