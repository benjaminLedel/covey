package chat

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"

	"github.com/google/uuid"

	"covey/internal/llm"
)

/* What the person might say next (#933).
 *
 * A message may bring its answers along (suggestions.go). For one that does
 * not — an answer, a result, a failure, a question asked without them — one
 * short turn on the fast tier reads the end of the conversation and writes the
 * messages the person is likely to send next. They stand in the message's meta like the others,
 * so every client shows them the same way.
 *
 * It is a turn of its own and not a field of the triage's answer: what is
 * said there is chosen from a list of actions, and a second thing to think
 * about there costs the first; and what a run says never passes the triage. */

// FollowupsMax: three can be read at a glance; a fourth is a menu.
const FollowupsMax = 3

const followupMaxTokens = 200

const followupSystem = `You read a work chat between a person and an AI colleague. The colleague has just written the last message. Write what the PERSON might send next, as buttons: a tap sends the words as they stand.

Answer with a JSON array of strings and nothing else: ["…","…"] — one to three, the likeliest first — or [] when nothing is likely.

A good one:
- follows from THIS conversation: it names the customer, the document, the figure or the matter the last messages are about, so that it would make no sense in another conversation;
- moves the matter on: the obvious next step with what was just found or done, the detail one would now want to know, or the correction one would make;
- is something this colleague can do, given who they are, and has not been done or answered above;
- is written as this person writes, addressed to the colleague, in the language of the conversation: a short request or question, complete in itself, at most 8 words and 60 characters.

When the last message asks the person something, the buttons are answers to it, and nothing else:
- where it names options, one button for each, in its words but as the person would say it;
- where yes or no is the answer, both, each with what follows from it: "Yes, send it", "No, wait until Monday". Agreeing to what was asked is an answer, whatever it is about;
- where only the person can know the answer — a name, a number, a place, a file — [].

Never:
- what fits any conversation: "Thanks", "What's next?", "Anything else?", "Tell me more", "Give me a summary";
- something the last message already answers, offers as done, or says is under way;
- a guess at a fact: no names, amounts, dates or addresses that do not stand in the conversation;
- two that amount to the same;
- unasked, anything that would send, pay, delete or publish without a look first: ask for a draft instead.

After a greeting, a thank-you, small talk or a goodbye the answer is []. One good suggestion is better than three; [] is better than one that does not fit.`

// Followups asks for the messages that could come next. Nothing likely is no
// error: the list is empty.
func Followups(ctx context.Context, p llm.Provider, r Rahmen, verlauf []Beitrag) ([]string, error) {
	if len(verlauf) == 0 {
		return nil, nil
	}
	var b strings.Builder
	b.WriteString("In what follows, \"you\" is the AI colleague; you write for the person.\n\n")
	stimme(&b, r.Rolle, r.Seele)
	person(&b, r.Gegenueber)
	gespraech(&b, verlauf[:len(verlauf)-1])
	letzte := verlauf[len(verlauf)-1].Text
	fmt.Fprintf(&b, "The colleague's last message:\n%s\n", kuerzen(letzte, 3000))
	if name := languageNames[baseLanguage(conversationLanguage(letzte, verlauf))]; name != "" {
		fmt.Fprintf(&b, "\n(The conversation is in %s, and so are the suggestions.)", name)
	}
	raw, err := p.Complete(ctx, llm.Request{
		Tier:       llm.TierFast,
		MaxTokens:  followupMaxTokens,
		NoThinking: true,
		System:     followupSystem,
		Messages:   []llm.Message{{Role: "user", Content: b.String()}},
	})
	if err != nil {
		return nil, err
	}
	return readFollowups(raw)
}

// readFollowups takes the list out of the answer, with or without a code
// fence around it.
func readFollowups(raw string) ([]string, error) {
	from, to := strings.Index(raw, "["), strings.LastIndex(raw, "]")
	if from < 0 || to < from {
		return nil, fmt.Errorf("follow-ups: no list in the answer")
	}
	var list []string
	if err := json.Unmarshal([]byte(raw[from:to+1]), &list); err != nil {
		return nil, fmt.Errorf("follow-ups: %w", err)
	}
	list = Suggestions(list)
	return list[:min(len(list), FollowupsMax)], nil
}

// Suggested says whether somebody has thought about suggestions for this
// message, also when none came of it.
func Suggested(m Message) bool {
	_, ok := m.Meta[MetaSuggestions]
	return ok
}

// Suggest puts suggestions beside a message that has none — only while it is
// still the last word of its conversation. An empty list is kept too: it says
// that nothing was likely, and nobody asks again (#946). Answers whether it
// did.
func (s *Store) Suggest(ctx context.Context, messageID uuid.UUID, suggestions []string) (bool, error) {
	meta := WithSuggestions(nil, suggestions)
	if meta == nil {
		meta = map[string]string{MetaSuggestions: "[]"}
	}
	tag, err := s.pool.Exec(ctx, `UPDATE conversation_messages m SET meta = coalesce(m.meta, '{}'::jsonb) || $2::jsonb
		WHERE m.id = $1 AND NOT coalesce(m.meta, '{}'::jsonb) ? 'suggestions'
		  AND NOT EXISTS (SELECT 1 FROM conversation_messages n
		       WHERE n.conversation_id = m.conversation_id AND n.created_at > m.created_at)`, messageID, meta)
	return err == nil && tag.RowsAffected() > 0, err
}
