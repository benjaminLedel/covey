package httpapi

// The chat with an agent (#298), since #440 a conversation between members
// (conversations.go): what the person and the agent say, beside the backlog
// and not a view on it. This file holds the per-agent thread endpoints, which
// stay as aliases onto the person's direct conversation with the agent, and
// the triage that decides what a message to an agent is.
//
// It is not a second orchestration path and not a conversational runtime. A
// message becomes a task or an answer, a reply becomes the resume input of a
// parked task, and the agent works its backlog exactly as before. What a task
// opened in a conversation reports back is written there as a message; the
// rest of the backlog stays in the backlog.
//
// What is deliberately NOT here: a role that sees only this surface. The five
// seat roles all describe somebody who administers something, and handing out
// agent_owner so that a colleague may type a sentence hands out the config of
// every agent with it. Until that role exists, the chat is open to the same
// people who may create a task by hand — which is the honest state, not the
// target state.

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"covey/internal/access"
	"covey/internal/agents"
	"covey/internal/backlog"
	"covey/internal/chat"
	"covey/internal/identity"
	"covey/internal/llm"
	"covey/internal/orchestrator"
	"covey/internal/push"
	"covey/internal/voice"
)

// chatEntry is one line of the thread. The kinds:
//
//	message  — what the person wrote
//	answer   — what the agent said
//	question — what a task opened here wants to know (it is parked)
//	result   — what came out of it
//	error    — what went wrong
//
// `note` was the agent's notes on its tasks; since #440 the thread mirrors
// nothing of the backlog, and the kind no longer occurs. Author is
// "chat:someone@example.org" for the person and "agent" for the agent; the
// surface only has to decide left or right from it.
type chatEntry struct {
	Kind string `json:"kind"`
	/* Die eigene Kennung des Eintrags — die Aufgabe, wenn es eine gibt, sonst
	   die Nachricht. Die Oberfläche gruppiert danach. */
	ID uuid.UUID `json:"id"`
	// The message itself, which a report names (#1033); ID is the task's
	// where there is one.
	MessageID uuid.UUID `json:"message_id"`
	/* Die Aufgabe, falls daraus Arbeit wurde. Fehlt bei einer Nachricht, die
	   der Agent einfach beantwortet hat — und das ist der ganze Punkt von
	   #302: Nicht jede Zeile hat einen Vorgang. */
	TaskID    *uuid.UUID `json:"task_id,omitempty"`
	TaskTitle string     `json:"task_title"`
	TaskState string     `json:"task_state"`
	Author    string     `json:"author"`
	Text      string     `json:"text"`
	At        time.Time  `json:"at"`
	/* The drafts a hiring task produced (#327). Only on the latest entry of
	   a task of the People department — a result or a question (#645) — read off the recording where the platform wrote them
	   (hiring.go, rule 3) — never off what the agent reported. The way to the
	   draft is the agent page, where hiring already is; there is no hire
	   action, and the thread does not pretend otherwise. */
	Drafts []entwurfKurz `json:"drafts,omitempty"`
	/* On a result or an error: what the agent said about it in the chat
	   (#411) — a few sentences told from the report, which stays in Text.
	   The surfaces show this and keep the report one tap away. Empty: not
	   told (no triage, not yet, or nothing to tell with). */
	Said string `json:"said,omitempty"`
	/* On a config_proposal (#491): the drafted change as the reader may see
	   and decide it (chatconfig.go). */
	Proposal *chat.ProposalCard `json:"proposal,omitempty"`
	// The files the message carries (#586), fetched through
	// /api/v1/chat/attachments/{id}.
	Attachments []chat.Attachment `json:"attachments,omitempty"`
	// The short answers the agent offers beside its question (#903).
	Suggestions []string `json:"suggestions,omitempty"`
	// Browser: the question asks for a person at the agent's browser (#959).
	Browser bool `json:"browser,omitempty"`
	// Login: the question asks for a login for this site (#961).
	Login string `json:"login,omitempty"`
	// Details: it asks for the details of this person, "site/field,field"
	// (#962).
	Details    string `json:"details,omitempty"`
	DetailsFor string `json:"details_for,omitempty"`
	// Connect: it asks for an account of this person at the named provider
	// (#985).
	Connect    string `json:"connect,omitempty"`
	ConnectFor string `json:"connect_for,omitempty"`
	// Notices: the agent wrote this because it noticed these (#986).
	Notices []chat.NoticeRef `json:"notices,omitempty"`
}

// entwurfKurz is a drafted colleague as the thread shows it: enough to
// recognise it and to get to its page.
type entwurfKurz struct {
	ID          uuid.UUID  `json:"id"`
	Slug        string     `json:"slug"`
	DisplayName string     `json:"display_name"`
	JobTitle    string     `json:"job_title"`
	HiredAt     *time.Time `json:"hired_at,omitempty"`
}

/*
offenerVorgang ist ein Hintergrundvorgang, wie die Leiste ihn zeigt: was er

	ist, wo er steht, woher er kam und seit wann er sich nicht mehr gerührt
	hat. Der Schritt kommt nicht von hier — den hat die Schale schon aus
	`/org/running`, und ihn zweimal zu holen hieße, ihn zweimal zu bezahlen.
*/
type offenerVorgang struct {
	ID      uuid.UUID `json:"id"`
	Title   string    `json:"title"`
	State   string    `json:"state"`
	Origin  string    `json:"origin"`
	Created time.Time `json:"created_at"`
	Updated time.Time `json:"updated_at"`
	// Redacted: opened in a conversation the reader is not in, and shown
	// without its title (conversationtasks.go).
	Redacted bool `json:"redacted,omitempty"`
}

// chatMark is one emoji on one task, already grouped: wie oft, und ob ich
// selbst dabei bin. Die Oberfläche braucht beides und sonst nichts.
type chatMark struct {
	Emoji string `json:"emoji"`
	Count int    `json:"count"`
	Mine  bool   `json:"mine"`
	/* Wer — gekürzt auf die ersten drei, für den Tooltip. Eine Liste von
	   vierzig Namen im Verlauf liest niemand. */
	Who []string `json:"who"`
}

type chatThread struct {
	Entries []chatEntry `json:"entries"`
	/* Denkt gerade nach: Es liegt eine angenommene Nachricht vor, für die die
	   Triage noch keine Entscheidung hat. Das ist das eine, was NICHT im
	   Verlauf steht — es ist kein Eintrag, sondern ein Zustand zwischen zwei
	   Einträgen. Der Ereignisstrom meldet es sofort; hier steht es, damit es
	   ein Neuladen der Seite übersteht. */
	Pending bool `json:"pending"`
	/* Was im Hintergrund läuft: die Vorgänge dieses Agenten, die noch nicht
	   fertig sind. Sie stehen NICHT in den Einträgen — dort steht, was gesagt
	   wurde, und ein Vorgang, der seit einer Stunde läuft, hat seit einer
	   Stunde nichts gesagt. Genau deshalb braucht er eine eigene Anzeige
	   (#308). */
	Tasks []offenerVorgang `json:"tasks"`
	/* Reaktionen je Aufgabe. Sie hängen an der Aufgabe und nicht am Eintrag
	   (internal/backlog/reactions.go) — die Oberfläche zeigt sie deshalb am
	   ersten Eintrag eines Vorgangs. */
	Marks map[string][]chatMark `json:"marks"`
	/* The direct conversation behind the thread (#440), once there is one,
	   and whether the person muted it. */
	ConversationID *uuid.UUID `json:"conversation_id,omitempty"`
	Muted          bool       `json:"muted"`
	// CanWrite: the organisation's reach lets the reader write to the agent.
	CanWrite bool `json:"can_write"`
}

// threadTasks is how far back a thread reaches. Whoever wants more than the
// last twenty exchanges with one agent is looking for a task, and the backlog
// has the search for that.
const threadTasks = 20

// threadMessages: wie viele Nachrichten dazukommen. Doppelt so viele wie
// Aufgaben, weil eine beantwortete Nachricht keine Aufgabe erzeugt — ein
// Verlauf kann also aus deutlich mehr Zeilen als Vorgängen bestehen.
const threadMessages = 40

/* sucheMessages: das Fenster, wenn gesucht wird.
 *
 * Zehnmal so weit wie das des Verlaufs. Weiter nicht: Wer darüber hinaus
 * sucht, sucht im Backlog, und der Verweis daneben führt dorthin — eine
 * Volltextsuche über die ganze Geschichte eines Agenten ist eine andere Sache
 * als das Durchsehen eines Gesprächs. */
const sucheMessages = 400

// handleThread is the direct conversation of the signed-in person with one
// agent, in the shape the thread had before conversations (#440) — the
// current app reads it, and so does the web's agent thread.
//
// It reads the conversation and nothing else: what the person and the agent
// said, and what a task opened here reported back. The agent's other tasks
// are not in it; what is still running stands beside it (Tasks), because the
// backlog is shared. A person who never wrote to the agent gets an empty
// thread, and no conversation is opened by looking.
func (s *Server) handleThread(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	out := chatThread{Entries: []chatEntry{}, Tasks: []offenerVorgang{}, Marks: map[string][]chatMark{}}
	convID, gibt, err := s.Chat.FindDirect(r.Context(), p.OrgID, chat.Human(p.ID), chat.Agent(id))
	if err != nil {
		mapErr(w, err)
		return
	}

	/* ?q= sucht im Gespräch statt es zu zeigen. Dafür reicht das Fenster
	   weiter zurück: Wer sucht, sucht das, was er nicht mehr sieht. */
	begriff := strings.TrimSpace(r.URL.Query().Get("q"))
	if gibt {
		var msgs []chat.Message
		if begriff != "" {
			msgs, err = s.Chat.Search(r.Context(), convID, []string{begriff}, sucheMessages)
			// Newest first from the search; a thread reads oldest first.
			for i, j := 0, len(msgs)-1; i < j; i, j = i+1, j-1 {
				msgs[i], msgs[j] = msgs[j], msgs[i]
			}
		} else {
			msgs, err = s.Chat.Page(r.Context(), convID, nil, threadMessages)
		}
		if err != nil {
			mapErr(w, err)
			return
		}
		s.kartenAnhaengen(r, msgs)
		if begriff == "" {
			s.suggestOnOpen(r.Context(), convID, id, p.Email, msgs)
		}
		for _, m := range msgs {
			out.Entries = append(out.Entries, alsEintrag(m, p.Email))
		}
	}

	/* Bei einer Suche bleibt es bei den Treffern. Reaktionen, der Denkzustand
	   und die Hintergrundvorgänge gehören zum Gespräch, nicht zu einer Liste
	   von Fundstellen — und drei Abfragen, die niemand ansieht, sind drei
	   Abfragen zu viel auf einem Weg, der bei jedem Tastendruck läuft. */
	if begriff != "" {
		writeJSON(w, http.StatusOK, out)
		return
	}

	if err := s.entwuerfeAnhaengen(r.Context(), id, out.Entries); err != nil {
		mapErr(w, err)
		return
	}
	out.Marks, err = s.marksOf(r, out.Entries)
	if err != nil {
		mapErr(w, err)
		return
	}
	out.Tasks, err = s.offeneVorgaenge(r.Context(), id, s.gespraechsLeser(p))
	if err != nil {
		mapErr(w, err)
		return
	}
	if out.CanWrite, err = s.Chat.Reaches(r.Context(), p.OrgID, p.ID, id, p.Role == identity.RoleOrgAdmin); err != nil {
		mapErr(w, err)
		return
	}
	// Writing gives work (FR-004): under the scoped model it takes work on
	// the agent as well, as the message route checks (erreicht).
	if acc, m := accessFrom(r); out.CanWrite && m == access.ModelScoped && acc.Level < access.Work {
		out.CanWrite = false
	}
	if gibt {
		if out.Pending, err = s.Chat.Pending(r.Context(), convID); err != nil {
			mapErr(w, err)
			return
		}
		out.ConversationID = &convID
		if c, err := s.Chat.Get(r.Context(), convID); err == nil {
			for _, m := range c.Active() {
				if m.Kind == chat.MemberHuman && m.ID == p.ID {
					out.Muted = m.Muted
				}
			}
		}
	}
	writeJSON(w, http.StatusOK, out)
}

/*
alsEintrag is a message of the conversation as a line of the old thread.

	What a person wrote is a `message` with the author the thread always
	had ("chat:<mail>"); what the agent said is an `answer`; a task's report
	is a `result` or an `error` whose Text is the report and whose Said is
	what the message retells of it, and a parked task's question is a
	`question`. The entry's id is the task's where there is one — the
	surfaces group by it.
*/
func alsEintrag(m chat.Message, email string) chatEntry {
	e := chatEntry{
		ID: m.ID, MessageID: m.ID, TaskID: m.TaskID, TaskTitle: m.TaskTitle, TaskState: m.TaskState,
		Text: m.Text, At: m.CreatedAt, Author: "agent", Kind: "answer",
		Attachments: m.Attachments, Suggestions: m.Suggestions, Notices: chat.NoticesIn(m.Meta),
	}
	if m.TaskID != nil {
		e.ID = *m.TaskID
	}
	switch {
	case m.AuthorKind == chat.MemberHuman:
		e.Kind, e.Author = "message", "chat:"+email
	case m.Kind == chat.MessageResult || m.Kind == chat.MessageError:
		e.Kind = m.Kind
		if m.Report != "" && m.Report != m.Text {
			e.Text, e.Said = m.Report, m.Text
		}
	case m.Kind == chat.MessageQuestion:
		e.Kind, e.Browser, e.Login = "question", m.Meta[chat.MetaBrowser] != "", m.Meta[chat.MetaLogin]
		e.Details, e.DetailsFor = m.Meta[chat.MetaDetails], m.Meta[chat.MetaDetailsFor]
		e.Connect, e.ConnectFor = m.Meta[chat.MetaConnect], m.Meta[chat.MetaConnectFor]
	case m.Kind == chat.MessageConfigProposal:
		// A client that does not know the kind shows Text, the proposal's
		// title and rationale (#491).
		e.Kind, e.Proposal = m.Kind, m.Proposal
	}
	return e
}

/*
entwuerfeAnhaengen puts the drafts a hiring task produced onto its latest entry

	(#327). Only for the People department — for everyone else the query would
	be a query for nothing — and read off the recording, where the platform
	wrote the provenance (hiring.go, rule 3). One query for the whole thread,
	not one per task.
*/
func (s *Server) entwuerfeAnhaengen(ctx context.Context, agentID uuid.UUID, entries []chatEntry) error {
	a, err := s.Registry.Get(ctx, agentID)
	if err != nil || a.Slug != peopleSlug {
		return nil
	}
	/* The drafts stand on a task's latest entry (#645) — a question too: a
	   run that drafts and then asks one more thing ends parked, and its
	   draft had no card until some later run ended with a result. Once per
	   task, not on every question it asked before. */
	letzter := map[uuid.UUID]int{}
	var tasks []uuid.UUID
	for i, e := range entries {
		if (e.Kind == "result" || e.Kind == "question") && e.TaskID != nil {
			if _, ok := letzter[*e.TaskID]; !ok {
				tasks = append(tasks, *e.TaskID)
			}
			letzter[*e.TaskID] = i
		}
	}
	if len(tasks) == 0 {
		return nil
	}
	rows, err := s.Pool.Query(ctx, `SELECT DISTINCT task_id, payload->>'drafted_agent'
		FROM recording_events WHERE task_id = ANY($1) AND kind='lifecycle'
		  AND payload->>'status'='agent_drafted'`, tasks)
	if err != nil {
		return err
	}
	defer rows.Close()
	je := map[uuid.UUID][]entwurfKurz{}
	for rows.Next() {
		var taskID uuid.UUID
		var raw string
		if rows.Scan(&taskID, &raw) != nil {
			continue
		}
		id, perr := uuid.Parse(raw)
		if perr != nil {
			continue
		}
		/* A draft that was rejected is deleted (spec/20) — then it is gone
		   from the thread too, and nothing here mourns it. */
		d, gerr := s.Registry.Get(ctx, id)
		if gerr != nil {
			continue
		}
		je[taskID] = append(je[taskID], entwurfKurz{ID: d.ID, Slug: d.Slug, DisplayName: d.DisplayName, JobTitle: d.JobTitle, HiredAt: d.HiredAt})
	}
	if rows.Err() != nil {
		return rows.Err()
	}
	for taskID, i := range letzter {
		entries[i].Drafts = je[taskID]
	}
	return nil
}

/*
offeneVorgaenge sind die Vorgänge, die noch laufen — das, was nach einer

	Nachricht im Hintergrund weitergeht.

*
* Alle, nicht nur die aus diesem Gespräch: Was ein Kollege sonst noch auf dem
* Tisch hat, ist der Grund, warum er auf das hier noch nicht gekommen ist. Die
* Herkunft steht daneben, damit man das eigene wiedererkennt.
*/
func (s *Server) offeneVorgaenge(ctx context.Context, agentID uuid.UUID, leser *gespraechsLeser) ([]offenerVorgang, error) {
	rows, err := s.Pool.Query(ctx,
		`SELECT id, title, state, origin, created_at, updated_at, conversation_id
		   FROM backlog_tasks
		  WHERE agent_id=$1 AND archived_at IS NULL
		    AND state IN ('open','in_progress','blocked')
		    AND (not_before IS NULL OR not_before <= now())
		  ORDER BY CASE state WHEN 'in_progress' THEN 0 WHEN 'blocked' THEN 1 ELSE 2 END,
		           created_at
		  LIMIT $2`, agentID, threadTasks)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []offenerVorgang{}
	var convs []*uuid.UUID
	for rows.Next() {
		var v offenerVorgang
		var conv *uuid.UUID
		if err := rows.Scan(&v.ID, &v.Title, &v.State, &v.Origin, &v.Created, &v.Updated, &conv); err != nil {
			return nil, err
		}
		out = append(out, v)
		convs = append(convs, conv)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	rows.Close()
	/* The backlog is shared, a conversation is not (conversationtasks.go):
	   a task opened in somebody else's conversation shows here as a task,
	   without its title. */
	for i := range out {
		if !leser.liest(ctx, convs[i]) {
			out[i].Title = backlog.RedactedTitle
			out[i].Redacted = true
		}
	}
	return out, nil
}

// marksOf collects the reactions of every task in the thread and groups them
// the way the surface reads them.
func (s *Server) marksOf(r *http.Request, entries []chatEntry) (map[string][]chatMark, error) {
	gesehen := map[uuid.UUID]bool{}
	ids := make([]uuid.UUID, 0, len(entries))
	for _, e := range entries {
		if e.TaskID == nil || gesehen[*e.TaskID] {
			continue
		}
		gesehen[*e.TaskID] = true
		ids = append(ids, *e.TaskID)
	}
	roh, err := s.Backlog.ReactionsByTasks(r.Context(), ids)
	if err != nil {
		return nil, err
	}
	ich := "human:" + principalFrom(r).Email
	out := map[string][]chatMark{}
	for id, liste := range roh {
		/* Die Reihenfolge ist die des ersten Auftretens, nicht die der
		   Häufigkeit: Eine Zeile, die beim Zählen umspringt, liest sich wie
		   ein Fehler. */
		pos := map[string]int{}
		for _, r := range liste {
			i, da := pos[r.Emoji]
			if !da {
				pos[r.Emoji] = len(out[id.String()])
				out[id.String()] = append(out[id.String()], chatMark{Emoji: r.Emoji})
				i = pos[r.Emoji]
			}
			m := &out[id.String()][i]
			m.Count++
			if r.Author == ich {
				m.Mine = true
			}
			if len(m.Who) < 3 {
				m.Who = append(m.Who, r.Author)
			}
		}
	}
	return out, nil
}

// handleReact toggles one reaction on one task.
func (s *Server) handleReact(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Emoji string `json:"emoji"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid body: expected {\"emoji\": \"…\"}")
		return
	}
	/* Ein Zeichen, nicht ein Satz. Die Grenze steht hier und nicht in der
	   Oberfläche: Ein zweiter Client wüsste nichts von ihr, und „Reaktion"
	   wäre dann ein Feld für Fließtext mit anderem Namen. */
	emoji := strings.TrimSpace(in.Emoji)
	if emoji == "" || len([]rune(emoji)) > 3 {
		writeErr(w, http.StatusBadRequest, "emoji is required and must be at most 3 characters")
		return
	}
	gesetzt, err := s.Backlog.React(r.Context(), id, emoji, "human:"+principalFrom(r).Email)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"set": gesetzt})
}

// chatTitle is the line the backlog shows for a message somebody typed.
//
// A task has a title, a chat message has none — so the first line becomes it
// and the whole text stays in the body. Cutting at a word boundary and not in
// the middle of a word keeps a board from filling up with halved words.
//
// The cut counts CHARACTERS, not bytes. Cut by bytes, a message in Japanese or
// Chinese — no spaces, three bytes per character — is severed inside a
// character, and the half character that is left is not valid UTF-8: Postgres
// refuses the insert (22021), the API answers 500, and the message is gone.
// This interface ships in ten languages, two of which hit that on an ordinary
// sentence.
func chatTitle(text string) string {
	first := strings.TrimSpace(strings.SplitN(text, "\n", 2)[0])
	zeichen := []rune(first)
	if len(zeichen) <= 80 {
		return first
	}
	cut := string(zeichen[:80])
	// The word boundary is a bonus, not the rule: a language that does not
	// separate words with spaces simply does not get one, and the cut stays
	// valid because it was made on characters.
	if i := strings.LastIndex(cut, " "); i > len(cut)/2 {
		cut = cut[:i]
	}
	return cut + "…"
}

// chatText reads the one field both writes take, and keeps two failures apart
// that used to answer the same sentence: a body that is not valid JSON (or
// carries a field nobody reads) is a different mistake from an empty message,
// and a client sending {"message": …} deserves to be told which one it made.
func chatText(w http.ResponseWriter, r *http.Request) (string, bool) {
	var in struct {
		Text string `json:"text"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid body: expected {\"text\": \"…\"}")
		return "", false
	}
	text := strings.TrimSpace(in.Text)
	if text == "" {
		writeErr(w, http.StatusBadRequest, "text is required")
		return "", false
	}
	return text, true
}

// handleChatMessage writes a message into the person's direct conversation
// with the agent (#440) — the alias the per-agent thread keeps, so that the
// current app goes on working. It answers in the shape it always had: the
// message with the author "chat:<mail>", and without triage the task.
func (s *Server) handleChatMessage(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	if !s.erreicht(w, r, id) || s.gestoppt(w, r, id) {
		return
	}
	// JSON as always, or a form with files (#586).
	var text string
	var files []chat.Attachment
	if isMultipart(r) {
		f, ok := readChatForm(w, r)
		if !ok {
			return
		}
		text, files = f.Text, f.Files
	} else {
		var ok bool
		if text, ok = chatText(w, r); !ok {
			return
		}
	}
	convID, err := s.Chat.Direct(r.Context(), p.OrgID, chat.Human(p.ID), chat.Agent(id), &p.ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	conv, err := s.Chat.Get(r.Context(), convID)
	if err != nil {
		mapErr(w, err)
		return
	}
	a, err := s.annehmen(r.Context(), conv, sprecherVon(p), text, nil, mitZone(nil, r), langFrom(r), files)
	if err != nil {
		writeChatErr(w, err)
		return
	}
	alt := map[string]any{
		"id": a.msg.ID, "org_id": a.msg.OrgID, "agent_id": id, "conversation_id": convID,
		"author": "chat:" + p.Email, "text": a.msg.Text, "created_at": a.msg.CreatedAt,
		"triage_state": a.msg.TriageState,
	}
	if len(a.msg.Attachments) > 0 {
		alt["attachments"] = a.msg.Attachments
	}
	if a.pending {
		writeJSON(w, http.StatusAccepted, map[string]any{"message": alt, "pending": true})
		return
	}
	var task any
	if len(a.tasks) > 0 {
		alt["task_id"] = a.tasks[0].ID
		task = a.tasks[0]
	}
	writeJSON(w, http.StatusCreated, map[string]any{"message": alt, "task": task, "answered": false})
}

// sprecher is who wrote a message, with what the triage needs of them.
type sprecher struct {
	id    uuid.UUID
	email string
	role  string
}

func sprecherVon(p identity.Principal) sprecher {
	return sprecher{id: p.ID, email: p.Email, role: p.Role}
}

// als is the speaker as the principal the answer rules ask about
// (darfAntworten): the triage acts on the backlog in their name.
func (w sprecher) als(orgID uuid.UUID) identity.Principal {
	return identity.Principal{OrgID: orgID, ID: w.id, Email: w.email, Role: w.role}
}

// angenommen is what became of a message: the message, the tasks opened
// without triage, and whether a triage still owes it a decision.
type angenommen struct {
	msg     chat.Message
	tasks   []backlog.Task
	pending bool
}

/*
annehmen writes a person's message and hands it to the agents it

	addresses (chat.Addressed): in a direct conversation the agent, in a group
	whoever is mentioned or replied to, in a conversation of people nobody.

	The message is written down first, always — before any model has seen it
	and whatever the triage decides afterwards. What somebody said is a fact;
	what is made of it is a judgement, and a judgement that fails must not
	swallow the fact.

	With the triage on, the request does not wait for the decision (202): the
	turn runs beside it, and what comes of it arrives over the event stream
	(`/api/v1/events`) the surfaces listen to anyway. Without triage there is
	nothing to wait for — a task costs one insert — and the caller gets it in
	the same answer.
*/
func (s *Server) annehmen(ctx context.Context, conv chat.Conversation, wer sprecher, text string, replyTo *chat.Message, meta map[string]string, lang string, files []chat.Attachment) (angenommen, error) {
	var out angenommen
	var agenten []uuid.UUID
	for _, m := range chat.Addressed(conv, text, replyTo) {
		/* A stopped agent takes no work (#414): in a direct conversation the
		   request is refused before this; in a group it is simply not
		   addressed, and the others still are. */
		var stop bool
		if err := s.Pool.QueryRow(ctx, `SELECT a.killed OR o.fleet_killed
			  FROM agents a JOIN organizations o ON o.id = a.org_id WHERE a.id = $1`, m.ID).Scan(&stop); err != nil || stop {
			continue
		}
		agenten = append(agenten, m.ID)
	}
	/* An answer to an open question answers it (#638) — without a model
	   deciding, and with the person's own words: the triage resumed a task
	   only when it picked the right short id, and with its paraphrase; with
	   the triage off the answer became a new task and the question stayed
	   open for good. */
	frage := s.offeneFrage(ctx, conv, agenten, replyTo)
	triage := false
	if len(agenten) > 0 {
		mode, err := s.Chat.Mode(ctx, conv.OrgID)
		if err != nil {
			return out, err
		}
		triage = mode == chat.TriageOn
	}
	/* Under an open question a plain message is not always its answer (#902):
	   "what is the difference?" and "can you also reorder the cards?" went to the
	   waiting run as if they were, and woke a sandbox for nothing. With the
	   triage on, it decides — and triageLauf keeps the promise of #638: the
	   person's own words, and the question when the turn fails. A reply to
	   the question itself says what it is, a message with files is no
	   matter for a turn that cannot open them, and the People department
	   works every message (entscheidungFuer): those answer directly. */
	if frage != nil && (replyTo != nil || len(files) > 0 || s.istPeople(ctx, frage.agent)) {
		triage = false
	}
	if triage {
		frage = nil
	}
	msg := chat.Message{
		ID: uuid.New(), ConversationID: conv.ID, AuthorKind: chat.MemberHuman, AuthorID: &wer.id,
		Text: text, Kind: chat.MessageText, Meta: meta,
	}
	if replyTo != nil {
		msg.ReplyTo = &replyTo.ID
	}
	if frage != nil {
		// Marked as antwortZustellen marks an answer given on the task.
		msg.Meta = map[string]string{}
		for k, v := range meta {
			msg.Meta[k] = v
		}
		msg.Meta["answer_to"] = frage.task.String()
		msg.Meta["question"] = frage.message.String()
		msg.TaskID = &frage.task
	}
	if triage {
		msg.TriageState = chat.StatePending
	}
	/* The files go into the agents' homes before the message is written
	   (#586): a home that refuses them refuses the message, and nothing
	   stands in the conversation that the agent was never given. */
	uniqueNames(files)
	if err := s.placeInHomes(ctx, conv.OrgID, wer, msg.ID, agenten, files); err != nil {
		return out, err
	}
	msg.Attachments = files
	msg, _, err := s.Chat.Post(ctx, msg)
	if err != nil {
		return out, err
	}
	out.msg = msg
	if len(agenten) == 0 {
		s.chatEreignis(conv.OrgID, uuid.Nil, conv.ID, "message", nil)
		return out, nil
	}
	if frage != nil {
		t, err := s.frageBeantworten(ctx, *frage, msg, wer.email)
		if err != nil {
			return out, err
		}
		if t != nil {
			out.tasks = append(out.tasks, *t)
		}
		s.chatEreignis(conv.OrgID, frage.agent, conv.ID, "task", nil)
		return out, nil
	}
	if !triage {
		for _, agentID := range agenten {
			/* Nobody decided what this message is, so the task is the
			   answer to it (#483): the run replies, and its result is the
			   reply in the conversation — not a report of the run. */
			t, err := s.aufgabeAusNachricht(ctx, conv, agentID, msg, chat.Entscheidung{}, msg.ForAgent(), wer.email, lang, true)
			if err != nil {
				return out, err
			}
			out.tasks = append(out.tasks, t)
		}
		for _, agentID := range agenten {
			s.chatEreignis(conv.OrgID, agentID, conv.ID, "task", nil)
		}
		return out, nil
	}

	/* Angenommen. Der Zug läuft daneben, mit einem Kontext, der nicht am
	   Request hängt: Dessen Kontext wird abgebrochen, sobald die Antwort
	   geschrieben ist, und ein Zug, den das Abschicken der Antwort abbricht,
	   liefe nie zu Ende. */
	/* Said in a call to one agent (#529): its spoken reply is streamed to
	   the caller while the turn writes it. */
	if chat.SaidInCall(msg) && len(agenten) == 1 {
		s.gesprochen.oeffnen(msg.ID, conv.ID)
	}
	go s.triageLauf(conv, agenten, msg, wer.als(conv.OrgID), lang)
	for _, agentID := range agenten {
		s.chatEreignis(conv.OrgID, agentID, conv.ID, "thinking", nil)
	}
	out.pending = true
	return out, nil
}

// offeneFrageRef is the question a message answers: the parked task, the
// question message in the conversation, and the agent it belongs to.
type offeneFrageRef struct {
	task, message, agent uuid.UUID
}

// frageBeantworten resumes the parked task with the person's own words, and
// notes them on it. Nil without an error: somebody else answered a moment ago,
// and the note stands.
func (s *Server) frageBeantworten(ctx context.Context, f offeneFrageRef, msg chat.Message, email string) (*backlog.Task, error) {
	if err := s.Backlog.Spoke(ctx, f.task, writer(msg)); err != nil {
		return nil, err
	}
	if _, err := s.Backlog.AddNote(ctx, f.task, "human:"+email, msg.Text); err != nil {
		return nil, err
	}
	t, err := s.Backlog.Answer(ctx, f.task, email, msg.ForAgent())
	switch {
	case err == nil:
		return &t, nil
	case errors.Is(err, backlog.ErrInvalidTransition):
		return nil, nil
	}
	return nil, err
}

func (s *Server) istPeople(ctx context.Context, agentID uuid.UUID) bool {
	a, err := s.Registry.Get(ctx, agentID)
	return err == nil && a.Slug == peopleSlug
}

/*
offeneFrage finds the open question a person's message answers (#638), or nil.

  - A reply to a question message answers that question, in any
    conversation, as long as its task still waits and its agent is
    addressed.
  - In a direct conversation a plain message answers the agent's question
    there while it is the last thing the agent said and its task, opened
    from this conversation, still waits — that is how a chat is answered:
    under the question, not with a button.

A reply to anything else, a group without a reply, and a question whose task
has moved on all answer nothing, and the message goes its usual way.
*/
func (s *Server) offeneFrage(ctx context.Context, conv chat.Conversation, agenten []uuid.UUID, replyTo *chat.Message) *offeneFrageRef {
	if len(agenten) == 0 {
		return nil
	}
	var f offeneFrageRef
	var err error
	switch {
	case replyTo != nil:
		if replyTo.Kind != chat.MessageQuestion || replyTo.TaskID == nil {
			return nil
		}
		err = s.Pool.QueryRow(ctx, `SELECT t.id, t.agent_id FROM backlog_tasks t
			WHERE t.id = $1 AND t.state = 'blocked' AND t.agent_id = ANY($2)`,
			*replyTo.TaskID, agenten).Scan(&f.task, &f.agent)
		f.message = replyTo.ID
	case conv.Kind == chat.KindDirect && len(agenten) == 1:
		/* Only a question of a task from this very conversation, and only
		   while it is the last thing the agent said here: a question a run
		   from elsewhere parked in the supervisor's conversation — waiting
		   on a customer, say — must not swallow the next request. */
		err = s.Pool.QueryRow(ctx, `SELECT m.id, t.id, t.agent_id FROM conversation_messages m
			JOIN backlog_tasks t ON t.id = m.task_id
			WHERE m.conversation_id = $1 AND m.kind = $2 AND t.agent_id = $3
			  AND t.conversation_id = $1 AND t.state = 'blocked'
			  AND NOT EXISTS (SELECT 1 FROM conversation_messages n
			                   WHERE n.conversation_id = $1 AND n.author_kind = $4
			                     AND n.created_at > m.created_at)
			ORDER BY m.created_at DESC LIMIT 1`,
			conv.ID, chat.MessageQuestion, agenten[0], chat.MemberAgent).Scan(&f.message, &f.task, &f.agent)
	default:
		return nil
	}
	if err != nil {
		if !errors.Is(err, pgx.ErrNoRows) {
			s.Log.Warn("chat: the open question could not be read", "conversation", conv.ID, "err", err)
		}
		return nil
	}
	return &f
}

// triageLaufFrist: so lange darf ein Zug dauern. Ein Modell, das länger
// braucht, hat nicht geantwortet — und die Nachricht wird zur Aufgabe, was
// ohnehin die Antwort auf jeden Fehler ist.
const triageLaufFrist = 90 * time.Second

/* triageLauf ist der Zug außerhalb des Requests — einer je angesprochenem
 * Agenten, nacheinander.
 *
 * Er endet IMMER mit einem Zustand an der Nachricht und einem Ereignis —
 * auch beim Absturz eines Modells, auch bei einem Fehler in der Datenbank.
 * Was er nicht darf, ist still enden: Eine angenommene Nachricht, zu der nie
 * etwas kommt, ist schlimmer als eine überflüssige Aufgabe.
 */
func (s *Server) triageLauf(conv chat.Conversation, agenten []uuid.UUID, msg chat.Message, wer identity.Principal, lang string) {
	ctx, abbrechen := context.WithTimeout(context.Background(), triageLaufFrist*time.Duration(len(agenten)))
	defer abbrechen()
	// The spoken reply streamed (#529) ends with the turn, its message written.
	defer s.gesprochen.schliessen(msg.ID)

	/* The events go out after the state is written: a surface that reloads
	   on the event must not still read "thinking". */
	type ereignis struct {
		agentID uuid.UUID
		zustand string
		daten   map[string]string
	}
	var ereignisse []ereignis
	zustand := chat.StateDone
	// The question this message may answer (#902); a reply to anything else
	// answers none.
	var frage *offeneFrageRef
	if msg.ReplyTo == nil {
		frage = s.offeneFrage(ctx, conv, agenten, nil)
	}
	for _, agentID := range agenten {
		entscheidung, offen, grund := s.triagieren(ctx, conv, agentID, msg, wer)
		/* The answer goes to the waiting task in the person's words, not in
		   the model's — also when no model decided: under a question, an
		   answer is what a message most likely is, and never a second task. */
		if frage != nil && (grund != "" ||
			entscheidung.Aktion == chat.AktionNotiz && offen[entscheidung.Aufgabe] == frage.task) {
			daten, err := s.antwortAnFrage(ctx, conv, *frage, msg, entscheidung, wer.Email)
			if err != nil {
				s.Log.Error("the answer to an open question was not applied", "agent", agentID, "message", msg.ID, "err", err)
				zustand = chat.StateFailed
				ereignisse = append(ereignisse, ereignis{agentID, "failed", nil})
				continue
			}
			ereignisse = append(ereignisse, ereignis{agentID, "noted", daten})
			continue
		}
		if a, err := s.Registry.Get(ctx, agentID); err == nil {
			entscheidung = entscheidungFuer(a.Slug, entscheidung)
		}
		ergebnis, daten, err := s.entscheidungAnwenden(ctx, conv, agentID, msg, entscheidung, offen, wer, lang)
		/* Why there was no answer (#416): a triage that failed became a task in
		   silence, and the reason stood only in the server log. It goes onto the
		   task as a triage note — visible at the task, kept out of the thread. */
		if err == nil && grund != "" && daten["task_id"] != "" {
			if id, perr := uuid.Parse(daten["task_id"]); perr == nil {
				if _, nerr := s.Backlog.AddNote(ctx, id, "triage:covey", "The triage could not decide, so the message became a task: "+grund); nerr != nil {
					s.Log.Warn("triage: the reason was not noted", "task", id, "err", nerr)
				}
			}
		}
		if err != nil {
			s.Log.Error("chat triage could not be applied", "agent", agentID, "message", msg.ID, "err", err)
			zustand = chat.StateFailed
			ereignisse = append(ereignisse, ereignis{agentID, "failed", nil})
			continue
		}
		ereignisse = append(ereignisse, ereignis{agentID, ergebnis, daten})
	}
	if err := s.Chat.SetTriage(ctx, msg.ID, zustand); err != nil {
		s.Log.Warn("chat message stays pending", "message", msg.ID, "err", err)
	}
	for _, e := range ereignisse {
		s.chatEreignis(conv.OrgID, e.agentID, conv.ID, e.zustand, e.daten)
		if e.zustand == "answered" && !chat.SaidInCall(msg) {
			s.suggestNext(ctx, conv.ID, e.agentID, wer.Email)
		}
	}
}

// antwortAnFrage applies the decision "this answers the open question" (#902):
// the task resumes, the message is marked as its answer, and what the agent
// says to it stands in the conversation.
func (s *Server) antwortAnFrage(ctx context.Context, conv chat.Conversation, f offeneFrageRef, msg chat.Message, e chat.Entscheidung, email string) (map[string]string, error) {
	t, err := s.frageBeantworten(ctx, f, msg, email)
	if err != nil {
		return nil, err
	}
	if err := s.Chat.MarkAnswer(ctx, msg.ID, f.task, f.message); err != nil {
		return nil, err
	}
	daten := map[string]string{"task_id": f.task.String(), "woken": strconv.FormatBool(t != nil)}
	if antwort := strings.TrimSpace(e.Antwort); antwort != "" {
		if _, _, err := s.Chat.Post(ctx, chat.Message{
			ConversationID: conv.ID, AuthorKind: chat.MemberAgent, AuthorID: &f.agent,
			Text: antwort, TaskID: &f.task, ReplyTo: &msg.ID, Meta: e.AnswerMeta(),
		}); err != nil {
			s.Log.Warn("chat: the reply to an answer was not written", "agent", f.agent, "err", err)
		} else {
			daten["answered"] = "true"
		}
	}
	return daten, nil
}

/*
entscheidungAnwenden führt aus, was die Triage beschlossen hat, und gibt

	zurück, was daraus geworden ist. Ein Fehler hier ist ein echter Fehler —
	die weiche Behandlung („im Zweifel eine Aufgabe") sitzt eine Ebene tiefer
	in triagieren(), wo sie hingehört.
*/
func (s *Server) entscheidungAnwenden(
	ctx context.Context,
	conv chat.Conversation,
	agentID uuid.UUID,
	msg chat.Message,
	entscheidung chat.Entscheidung,
	offen map[string]uuid.UUID,
	wer identity.Principal,
	lang string,
) (string, map[string]string, error) {
	email := wer.Email
	/* A change to the agent's own configuration (#491): drafted and stored
	   as a proposal a person accepts — offered only while the organisation
	   has the trial on (triagieren turns it into a task otherwise). */
	if entscheidung.Aktion == chat.AktionKonfig {
		return s.konfigVorschlagen(conv, agentID, msg, entscheidung, lang)
	}
	/* Die Notiz an eine laufende Aufgabe: Statt eines zweiten Vorgangs für
	   dieselbe Sache bekommt der bestehende, was dazugekommen ist — und wenn
	   er auf eine Antwort wartete, weckt ihn das über denselben Weg wie eine
	   Antwort von Hand. */
	if entscheidung.Aktion == chat.AktionNotiz {
		ziel, bekannt := offen[entscheidung.Aufgabe]
		/* Asked again here, not only when the list was built: the note
		   answers the task in the writer's name, and the answer route asks
		   the same (darfAntworten) — the task may have moved meanwhile, and
		   a decision is never trusted for more than it was shown. */
		if bekannt {
			t, err := s.Backlog.Get(ctx, ziel)
			bekannt = err == nil && t.AgentID == agentID &&
				s.notizZiel(ctx, wer, s.imGespraechZeigbar(conv), t)
		}
		if !bekannt {
			/* Eine Kennung, die es nicht gibt: Das Modell hat sich eine
			   ausgedacht, und dann ist es eine neue Aufgabe — nie eine
			   stillschweigend verworfene Nachricht. */
			entscheidung = chat.Entscheidung{Aktion: chat.AktionAufgabe}
		} else {
			/* `triage:` und nicht `human:`: Die Notiz ist das, was der Zug aus
			   der Nachricht gemacht hat, damit der Lauf sie versteht — nicht
			   das, was jemand gesagt hat. Das Gesagte steht schon als
			   Nachricht im Gespräch. */
			if err := s.Backlog.Spoke(ctx, ziel, writer(msg)); err != nil {
				return "", nil, err
			}
			if _, err := s.Backlog.AddNote(ctx, ziel, "triage:"+email, entscheidung.Text); err != nil {
				return "", nil, err
			}
			geweckt := "false"
			if _, err := s.Backlog.Answer(ctx, ziel, email, entscheidung.Text); err == nil {
				geweckt = "true"
			}
			if err := s.Chat.LinkTask(ctx, msg.ID, ziel); err != nil {
				return "", nil, err
			}
			daten := map[string]string{"task_id": ziel.String(), "woken": geweckt}
			/* What the person hears (#460): the note stands at the task and
			   nowhere else, and a message that added something and asked
			   something got no word back. */
			if antwort := strings.TrimSpace(entscheidung.Antwort); antwort != "" {
				if _, _, err := s.Chat.Post(ctx, chat.Message{
					ConversationID: conv.ID, AuthorKind: chat.MemberAgent, AuthorID: &agentID,
					Text: antwort, TaskID: &ziel, ReplyTo: &msg.ID, Meta: entscheidung.AnswerMeta(),
				}); err != nil {
					s.Log.Warn("chat: the reply to a note was not written", "agent", agentID, "err", err)
				} else {
					daten["answered"] = "true"
				}
			}
			return "noted", daten, nil
		}
	}

	if entscheidung.Aktion == chat.AktionAntwort {
		if _, _, err := s.Chat.Post(ctx, chat.Message{
			ConversationID: conv.ID, AuthorKind: chat.MemberAgent, AuthorID: &agentID,
			Text: entscheidung.Text, ReplyTo: &msg.ID, Meta: entscheidung.AnswerMeta(),
		}); err != nil {
			return "", nil, err
		}
		return "answered", nil, nil
	}

	if entscheidung.Wiederholt != "" && strings.TrimSpace(entscheidung.Text) != "" {
		if ok, err := s.wiederholen(ctx, conv, agentID, msg, entscheidung, email); err != nil {
			return "", nil, err
		} else if ok {
			return "answered", nil, nil
		}
		// Not said: the run says itself what it set up.
		entscheidung.Text = ""
	}

	t, err := s.aufgabeAusNachricht(ctx, conv, agentID, msg, entscheidung, msg.ForAgent(), email, lang, false)
	if err != nil {
		return "", nil, err
	}
	/* What a colleague says before going off to do it (#411): a task that
	   started in silence left the person looking at a background item. The
	   triage wrote the sentence; a task opened without it (the triage failed,
	   or the People department's brief) stays quiet as before. */
	if ack := strings.TrimSpace(entscheidung.Text); ack != "" {
		if _, _, err := s.Chat.Post(ctx, chat.Message{
			ConversationID: conv.ID, AuthorKind: chat.MemberAgent, AuthorID: &agentID,
			Text: ack, TaskID: &t.ID, ReplyTo: &msg.ID, Meta: entscheidung.AnswerMeta(),
		}); err != nil {
			s.Log.Warn("chat: the acknowledgement was not written", "agent", agentID, "err", err)
		}
	}
	return "task", map[string]string{"task_id": t.ID.String()}, nil
}

// zoneHeader names the client's time zone, as parseZone reads it.
const zoneHeader = "X-Covey-Zone"

// mitZone adds the client's zone to what a message keeps, where it names a
// valid one.
func mitZone(meta map[string]string, r *http.Request) map[string]string {
	z := r.Header.Get(zoneHeader)
	if z == "" || len(z) > 64 {
		return meta
	}
	if _, _, err := parseZone(z); err != nil {
		return meta
	}
	out := map[string]string{chat.MetaZone: z}
	for k, v := range meta {
		out[k] = v
	}
	return out
}

// uhrVon is the clock of the person who wrote the message; the server's where
// the client named no zone.
func uhrVon(msg chat.Message) time.Time {
	return backlog.ClockIn(time.Now(), msg.Meta[chat.MetaZone])
}

// wiederholen sets up what a message asks for again and again (#957), and says
// so. False where that cannot be done as decided — a rhythm nobody can read, or
// too many already: then the message becomes a task, whose run sees the
// person's words and sorts it out. The People department takes briefs only.
func (s *Server) wiederholen(ctx context.Context, conv chat.Conversation, agentID uuid.UUID, msg chat.Message, e chat.Entscheidung, email string) (bool, error) {
	if a, err := s.Registry.Get(ctx, agentID); err != nil || a.Slug == peopleSlug {
		return false, nil
	}
	body := strings.TrimSpace(e.Rumpf)
	if said := strings.TrimSpace(msg.ForAgent()); said != "" {
		body += "\n\nWhat was asked for, word for word: " + said
	}
	_, err := s.Backlog.SetRoutine(ctx, backlog.Routine{
		OrgID: conv.OrgID, AgentID: agentID, ConversationID: &conv.ID,
		Title: e.Titel, Body: body, Rhythm: e.Wiederholt, Zone: msg.Meta[chat.MetaZone], CreatedBy: "chat:" + email, RequestedBy: writer(msg),
	}, time.Now())
	if err != nil {
		s.Log.Warn("triage: nothing recurring was set up — the message becomes a task", "agent", agentID, "err", err)
		return false, nil
	}
	_, _, err = s.Chat.Post(ctx, chat.Message{
		ConversationID: conv.ID, AuthorKind: chat.MemberAgent, AuthorID: &agentID,
		Text: e.Text, ReplyTo: &msg.ID, Meta: e.AnswerMeta(),
	})
	return err == nil, err
}

// writer is the person who wrote a message, nil where an agent did.
func writer(msg chat.Message) *uuid.UUID {
	if msg.AuthorKind != chat.MemberHuman {
		return nil
	}
	return msg.AuthorID
}

/*
aufgabeAusNachricht legt den Vorgang an und hängt die Nachricht daran.

	`origin` sagt, woher die Arbeit kam, und der Chat ist eine Herkunft neben
	manual, schedule und webhook:… — keine neue Art Aufgabe. Wohin sie sich
	zurückmeldet, steht daneben (conversation_id, #440): in das Gespräch, aus
	dem sie kam, und nirgends sonst.
*/
func (s *Server) aufgabeAusNachricht(
	ctx context.Context,
	conv chat.Conversation,
	agentID uuid.UUID,
	msg chat.Message,
	entscheidung chat.Entscheidung,
	text, email, lang string,
	antwort bool,
) (backlog.Task, error) {
	titel, rumpf := entscheidung.Titel, entscheidung.Rumpf
	if titel == "" {
		titel, rumpf = chatTitle(text), text
	}
	/* A message to the People department is a brief (#327). Her playbook
	   counts on the frame the console's brief builds — the company, the
	   connected target systems, who asked — and a bare sentence made her
	   guess at all three. The same body, from the same builder, so that the
	   two doors lead into the same room. */
	if a, err := s.Registry.Get(ctx, agentID); err == nil && a.Slug == peopleSlug {
		/* The title too: the triage's reading of a brief is the wrong one
		   ("clarify which tickets were handled" for "somebody who handles the
		   tickets"), and the brief's title is the person's own first line. */
		titel = briefTitle(lang, text)
		rumpf = s.briefBody(ctx, identity.Principal{OrgID: conv.OrgID, Email: email}, lang, text, "", "", "")
		/* A brief is work whatever the switch says, and its result carries
		   the drafts the thread shows beside it (#327). */
		antwort = false
	}
	/* What the message refers to (#413). A run sees its task and not the
	   conversation; "do the same for Initech" or "and the other one?" needs
	   what came before. The last part of the conversation goes into the
	   body, the message itself excepted — it is the task. */
	rumpf += s.gespraechFuerLauf(ctx, conv.ID, agentID, msg.ID)
	/* For later (#956). A moment that cannot be read is no reason to lose the
	   work: it starts now, and the run, which sees the person's words and
	   their clock, puts it off itself. */
	jetzt := uhrVon(msg)
	if msg.Meta[chat.MetaZone] != "" {
		rumpf += "\n\n(Written on " + jetzt.Format("Monday, 2006-01-02 15:04 (-07:00)") + ", the person's time.)"
	}
	var wann *time.Time
	if entscheidung.Wann != "" && !antwort {
		if at, err := backlog.Later(entscheidung.Wann, jetzt); err != nil {
			s.Log.Warn("triage: the moment was not understood — the task starts now", "agent", agentID, "err", err)
		} else {
			wann = &at
		}
	}
	var t backlog.Task
	var err error
	/* Said in a call (#502): the reply or the result is heard as well as
	   read. Marked with the row, so that the run of a chat answer is told
	   at dispatch to give a spoken form too. */
	t, err = s.Backlog.CreateFromMessage(ctx, conv.OrgID, agentID, titel, rumpf, "chat:"+email, conv.ID, antwort, chat.SaidInCall(msg), wann, writer(msg))
	if err != nil {
		return backlog.Task{}, err
	}
	if err := s.Chat.LinkTask(ctx, msg.ID, t.ID); err != nil {
		return backlog.Task{}, err
	}
	return t, nil
}

/* chatEreignis meldet, was mit einem Gespräch geschehen ist.
 *
 * Es ist dieselbe Leitung, über die Aufgaben, Läufe und Freigaben kommen, und
 * sie ist bereits je Organisation abgegrenzt (broadcast.go). Das Ereignis
 * sagt nur, welches Gespräch sich bewegt hat, nicht was darin steht — die
 * Oberfläche holt es daraufhin selbst, und dort gilt, wer Mitglied ist.
 * `state` ist dabei, weil eine Sache NICHT im Gespräch steht: dass gerade
 * nachgedacht wird. */
func (s *Server) chatEreignis(orgID, agentID, convID uuid.UUID, zustand string, daten map[string]string) {
	if s.Orch == nil {
		return
	}
	d := map[string]string{"state": zustand, "conversation_id": convID.String()}
	for k, v := range daten {
		d[k] = v
	}
	ev := orchestrator.Event{Type: "chat", OrgID: orgID, Data: d}
	if agentID != uuid.Nil {
		ev.AgentID = agentID.String()
	}
	s.Orch.Events().Publish(ev)
}

/* NachholenOffeneTriage holt nach, was ein Neustart unterbrochen hat.
 *
 * Eine Nachricht wird angenommen und dann entschieden; dazwischen liegt ein
 * Zug, der Sekunden dauert. Stirbt die Control Plane in diesem Fenster, stünde
 * die Nachricht für immer auf `pending` — angenommen, aber ohne Antwort und
 * ohne Aufgabe. Das ist genau der Verlust, den die Warteschlange verhindern
 * soll, also wird beim Hochfahren aufgeräumt.
 *
 * Es wird nicht in einer Schleife gepollt: Der gewöhnliche Weg ist die
 * Goroutine aus dem Request, und dies hier ist das Netz darunter. */
func (s *Server) NachholenOffeneTriage(ctx context.Context) {
	if s.Chat == nil {
		return
	}
	offen, err := s.Chat.Liegengeblieben(ctx, 50)
	if err != nil {
		s.Log.Warn("could not look for unfinished chat triage", "err", err)
		return
	}
	for _, m := range offen {
		conv, err := s.Chat.Get(ctx, m.ConversationID)
		if err != nil || m.AuthorID == nil {
			continue
		}
		wer := identity.Principal{OrgID: conv.OrgID, ID: *m.AuthorID}
		if err := s.Pool.QueryRow(ctx, `SELECT email, role FROM humans WHERE id = $1`, *m.AuthorID).Scan(&wer.Email, &wer.Role); err != nil {
			continue
		}
		var bezug *chat.Message
		if m.ReplyTo != nil {
			if b, err := s.Chat.Message(ctx, *m.ReplyTo); err == nil {
				bezug = &b
			}
		}
		var agenten []uuid.UUID
		for _, a := range chat.Addressed(conv, m.Text, bezug) {
			agenten = append(agenten, a.ID)
		}
		if len(agenten) == 0 {
			continue
		}
		s.Log.Info("finishing chat triage left over from a restart", "message", m.ID, "conversation", conv.ID)
		/* The language of the request is gone with the restart; the brief
		   frame then reads in English, which every playbook reads. */
		go s.triageLauf(conv, agenten, m, wer, "")
	}
}

// triagieren runs the turn — or says "task" without asking anybody.
//
// Every failure lands on the same answer: open the task. An organisation
// without the switch, without a credential, without a reachable provider, or
// with a model that answered nonsense gets the behaviour it had before #302,
// and nobody has to be told about it. The one thing that must never happen is
// that a message disappears because a model was not available.
//
// What the turn sees (#440): the end of THIS conversation, and — beyond it —
// the agent's own backlog, open and recently finished, which it reads and
// writes; a search reaches further into both. That is prompt context and not
// tool calls: the turn is one JSON decision, and a backlog read costs no
// credential and leaves nothing.
func (s *Server) triagieren(ctx context.Context, conv chat.Conversation, agentID uuid.UUID, msg chat.Message, wer identity.Principal) (chat.Entscheidung, map[string]uuid.UUID, string) {
	aufgabe := chat.Entscheidung{Aktion: chat.AktionAufgabe}
	email := wer.Email

	mode, err := s.Chat.Mode(ctx, conv.OrgID)
	if err != nil || mode != chat.TriageOn {
		return aufgabe, nil, ""
	}
	/* A message with files is work for a run (#586): the turn reads text
	   and cannot open a PDF, and an answer from it would be an answer about
	   a file nobody looked at. */
	if len(msg.Attachments) > 0 {
		return aufgabe, nil, ""
	}
	provider, err := s.resolveOrgLLM(ctx, conv.OrgID)
	if err != nil {
		return aufgabe, nil, "no model is configured for the control plane"
	}
	verlauf, err := s.verlaufFuer(ctx, conv.ID, agentID, msg.ID, triageKontext)
	if err != nil {
		s.Log.Warn("triage: the conversation could not be read — the message becomes a task", "agent", agentID, "err", err)
		return aufgabe, nil, "the conversation could not be read: " + err.Error()
	}
	/* What the turn is shown of the backlog it may say here, and a task
	   it may write a note onto is one the writer may answer
	   (conversationtasks.go). */
	zeigbar := s.imGespraechZeigbar(conv)
	liste, nach := s.offeneAufgaben(ctx, agentID, wer, zeigbar)
	fertig := s.fertigeAufgaben(ctx, agentID, zeigbar)
	rahmen := chat.Rahmen{
		Rolle: s.rolleVon(ctx, agentID), Seele: s.seeleVon(ctx, agentID),
		Gegenueber: s.gegenueberVon(ctx, conv.OrgID, email),
		Raum:       chat.Raum(conv, agentID, s.nameVon(ctx, conv.OrgID, email), true),
		Jetzt:      uhrVon(msg),
		// Said in a call (#502): the turn gives a spoken form too.
		Anruf: chat.SaidInCall(msg),
	}
	if rs, err := s.Backlog.RoutinesOf(ctx, agentID, &conv.ID); err == nil {
		for _, r := range rs {
			rahmen.Regelmaessig = append(rahmen.Regelmaessig, fmt.Sprintf("%s — %s, next on %s",
				r.Title, r.Rhythm, backlog.ClockIn(r.NextAt, r.Zone).Format("Monday, 2006-01-02 15:04 (-07:00)")))
		}
	}
	/* The trial of #491: the fifth choice, and the heartbeat to answer
	   questions about it from. */
	if an, err := s.Chat.ConfigProposals(ctx, conv.OrgID); err == nil && an {
		rahmen.Vorschlaege = true
		if cv, err := s.Registry.CurrentConfig(ctx, agentID); err == nil {
			rahmen.Takt = cv.Files["HEARTBEAT.md"]
		}
	}
	meta := s.chatStimme(ctx, &rahmen, conv.OrgID, agentID, conv.ID, email)
	organisation := s.organisationVon(ctx, agentID)

	/* Ein Zug, einmal wiederholt (#416): Ein Modell, das einmal nicht
	   antwortet oder unlesbar antwortet, tut es beim zweiten Mal meist doch —
	   und jeder Fehlschlag wird eine Aufgabe, die eine Sandbox hochfährt, um
	   „wie geht's?" zu beantworten. */
	/* In a call, the spoken form goes to the caller as it is written
	   (#529) — once: a turn that failed after it began speaking is not
	   streamed again, its retry is heard when its message is there. */
	gestreamt := false
	if rahmen.Anruf {
		rahmen.Gesprochen = func(satz string) bool {
			gestreamt = true
			return s.gesprochen.satz(msg.ID, satz)
		}
		rahmen.GesprochenEnde = func() { s.gesprochen.gesagt(msg.ID) }
	}
	zug := func(suche *chat.Suche) (chat.Entscheidung, error) {
		e, err := chat.Triagieren(ctx, provider, rahmen, organisation, liste, fertig, verlauf, msg.Text, suche)
		if err != nil && ctx.Err() == nil {
			if gestreamt {
				rahmen.Gesprochen, rahmen.GesprochenEnde = nil, nil
			}
			s.Log.Warn("triage turn failed, trying once more", "agent", agentID, "err", err)
			e, err = chat.Triagieren(ctx, provider, rahmen, organisation, liste, fertig, verlauf, msg.Text, suche)
		}
		return e, err
	}
	e, err := zug(nil)
	if err == nil && e.Aktion == chat.AktionSuche {
		treffer := s.suchen(ctx, agentID, conv.ID, organisation, e.Anfrage, zeigbar)
		e, err = zug(&chat.Suche{Anfrage: e.Anfrage, Treffer: treffer})
		if err == nil && e.Aktion == chat.AktionSuche {
			err = errors.New("the model asked to search a second time")
		}
	}
	if err != nil {
		s.Log.Warn("triage failed — the message becomes a task", "agent", agentID, "err", err)
		return aufgabe, nil, err.Error()
	}
	/* A config decision that was not offered is work: the model chose a
	   door that is closed, and the wish still must not get lost. */
	if e.Aktion == chat.AktionKonfig && !rahmen.Vorschlaege {
		e = chat.Entscheidung{Aktion: chat.AktionAufgabe, Titel: e.Titel, Rumpf: e.Aenderung, Text: ""}
	}
	e.Meta = meta
	return e, nach, ""
}

// verlaufFuer is the end of the conversation as a turn of this agent reads
// it: its own lines as "you", everybody else by name. The message being
// decided is left out — the turn gets it as "the new message".
func (s *Server) verlaufFuer(ctx context.Context, convID, agentID, ohne uuid.UUID, n int) ([]chat.Beitrag, error) {
	msgs, err := s.Chat.Page(ctx, convID, nil, n+1)
	if err != nil {
		return nil, err
	}
	var out []chat.Beitrag
	for _, m := range msgs {
		if m.ID == ohne {
			continue
		}
		out = append(out, beitrag(m, agentID))
	}
	if len(out) > n {
		out = out[len(out)-n:]
	}
	return out, nil
}

func beitrag(m chat.Message, agentID uuid.UUID) chat.Beitrag {
	wer := m.AuthorName
	switch {
	case m.By(chat.Agent(agentID)):
		wer = "you"
	case wer == "" && m.AuthorKind == chat.MemberAgent:
		wer = "an AI colleague"
	case wer == "":
		wer = "a person"
	}
	return chat.Beitrag{Wer: wer, Text: m.ForAgent()}
}

// laufKontext: how much of the conversation a task from the chat carries.
const laufKontext = 10

// gespraechFuerLauf is the conversation before a message, for the body of the
// task made from it (#413). Empty when there is none.
func (s *Server) gespraechFuerLauf(ctx context.Context, convID, agentID, ohne uuid.UUID) string {
	verlauf, err := s.verlaufFuer(ctx, convID, agentID, ohne, laufKontext)
	if err != nil {
		return ""
	}
	var b strings.Builder
	for _, m := range verlauf {
		text := strings.Join(strings.Fields(m.Text), " ")
		if r := []rune(text); len(r) > 800 {
			text = string(r[:800]) + " […]"
		}
		fmt.Fprintf(&b, "- %s: %s\n", m.Wer, text)
	}
	if b.Len() == 0 {
		return ""
	}
	return "\n\n---\nEarlier in this conversation, oldest first (for context — the task is the message above; \"you\" is you):\n" + b.String()
}

/*
entscheidungFuer is the one exception to "the agent decides" (#302): the

	People department does not answer briefs, she works them (#327).

	The triage is a cheap turn in the control plane — no target systems, no
	org chart, no configs of the colleagues — and a description of a job read
	by it looks like a question about the job: "somebody who handles the
	tickets on Zendesk" came back as "I cannot see which tickets were handled".
	Her playbook exists precisely so that this sentence becomes a draft after
	looking at what is connected here; an answer from a turn that cannot look
	is the guess the brief is there to avoid. A note onto a brief that is
	already running stays a note — that is how her question gets its reply.
*/
func entscheidungFuer(slug string, e chat.Entscheidung) chat.Entscheidung {
	if slug == peopleSlug && e.Aktion == chat.AktionAntwort {
		return chat.Entscheidung{Aktion: chat.AktionAufgabe}
	}
	return e
}

// offeneAufgaben ist der Blick des Agenten auf seinen eigenen Backlog: was
// noch läuft, knapp genug, dass es in einen Prompt passt.
//
// Die kurze Kennung sind die ersten vier Zeichen der UUID. Sie ist keine
// Adresse, sondern ein Griff für diesen einen Zug — deshalb kommt die
// Zuordnung zurück und wird nicht aus dem Text wieder aufgelöst: Was das
// Modell sagt, wird nie zu einer Kennung, die irgendwo hinzeigt, die es sich
// nicht selbst hat zeigen lassen.
//
// Only tasks a note may go onto (notizZiel): one the writer may answer, whose
// title may be said in this conversation. A note answers a parked task in the
// writer's name, and the answer route refuses whoever darfAntworten refuses.
func (s *Server) offeneAufgaben(ctx context.Context, agentID uuid.UUID, wer identity.Principal,
	zeigbar func(context.Context, *uuid.UUID) bool) ([]chat.Offen, map[string]uuid.UUID) {
	tasks, err := s.Backlog.ListByAgent(ctx, agentID, false)
	if err != nil {
		return nil, nil
	}
	fragen := s.offeneFragen(ctx, agentID)
	liste := make([]chat.Offen, 0, len(tasks))
	nach := map[string]uuid.UUID{}
	for _, t := range tasks {
		switch t.State {
		case backlog.StateOpen, backlog.StateInProgress, backlog.StateBlocked:
		default:
			continue
		}
		if !s.notizZiel(ctx, wer, zeigbar, t) {
			continue
		}
		kurz := t.ID.String()[:4]
		if _, doppelt := nach[kurz]; doppelt {
			continue
		}
		nach[kurz] = t.ID
		status := t.State
		if t.NotBefore != nil && t.NotBefore.After(time.Now()) {
			status = "put off until " + t.NotBefore.Format("Monday, 2006-01-02 15:04 (-07:00)")
		}
		liste = append(liste, chat.Offen{
			Kurz:   kurz,
			Titel:  t.Title,
			Status: status,
			Alter:  alter(t.CreatedAt),
			Frage:  fragen[t.ID],
		})
		if len(liste) >= triageAufgaben {
			break
		}
	}
	return liste, nach
}

// offeneFragen are the questions the agent's parked tasks wait on (#902), as
// they stand on the blocked edge. Best effort: without them the turn sees
// that a task is blocked and not what for.
func (s *Server) offeneFragen(ctx context.Context, agentID uuid.UUID) map[uuid.UUID]string {
	out := map[uuid.UUID]string{}
	rows, err := s.Pool.Query(ctx, `
		SELECT DISTINCT ON (t.id) t.id, trim(regexp_replace(coalesce(tr.note, ''), '^blocked:', ''))
		  FROM backlog_tasks t JOIN task_transitions tr ON tr.task_id = t.id AND tr.to_state = 'blocked'
		 WHERE t.agent_id = $1 AND t.state = 'blocked' AND t.archived_at IS NULL
		 ORDER BY t.id, tr.id DESC`, agentID)
	if err != nil {
		return out
	}
	defer rows.Close()
	for rows.Next() {
		var id uuid.UUID
		var frage string
		if rows.Scan(&id, &frage) == nil {
			out[id] = frage
		}
	}
	return out
}

/*
fertigeAufgaben ist der zweite Teil des eigenen Blicks: was zuletzt fertig

	wurde, und was dabei herauskam.

*
* Nur so lässt sich „ist das gestern rausgegangen?" beantworten, statt dafür
* eine Aufgabe zu eröffnen — der Satz, an dem spec/28 die ganze Triage
* aufhängt. Die Ergebnisse sind das Teuerste an diesem Prompt, deshalb sind es
* wenige und gekürzte.
*
* Das Archiv bleibt draußen: Was jemand weggelegt hat, ist aus dem Gespräch
* heraus — dieselbe Grenze wie im Verlauf.
*/
//
// Tasks from conversations whose content may not be said here are left out
// (imGespraechZeigbar) before the limit, so that the five are five that count.
func (s *Server) fertigeAufgaben(ctx context.Context, agentID uuid.UUID, zeigbar func(context.Context, *uuid.UUID) bool) []chat.Fertig {
	rows, err := s.Pool.Query(ctx,
		`SELECT title, state, coalesce(result,''), coalesce(error,''), updated_at, conversation_id
		   FROM backlog_tasks
		  WHERE agent_id=$1 AND state IN ('done','failed') AND archived_at IS NULL
		  ORDER BY updated_at DESC LIMIT $2`, agentID, triageFertigFenster)
	if err != nil {
		return nil
	}
	defer rows.Close()
	type zeile struct {
		f                chat.Fertig
		ergebnis, fehler string
		wann             time.Time
		conv             *uuid.UUID
	}
	var zeilen []zeile
	for rows.Next() {
		var z zeile
		if err := rows.Scan(&z.f.Titel, &z.f.Ausgang, &z.ergebnis, &z.fehler, &z.wann, &z.conv); err != nil {
			break
		}
		zeilen = append(zeilen, z)
	}
	rows.Close()
	var out []chat.Fertig
	for _, z := range zeilen {
		if len(out) >= triageFertig {
			break
		}
		if !zeigbar(ctx, z.conv) {
			continue
		}
		f, ergebnis, fehler, wann := z.f, z.ergebnis, z.fehler, z.wann
		f.Alter = alter(wann)
		// A chat answer from a call keeps its spoken form in its result (#502).
		f.Ergebnis, _, _ = chat.SplitSpoken(ergebnis)
		if f.Ausgang == backlog.StateFailed && fehler != "" {
			f.Ergebnis = fehler
		}
		out = append(out, f)
	}
	/* Umgedreht: Der Prompt liest sich von alt nach neu, wie das Gespräch
	   darüber. Die Abfrage musste andersherum sortieren, um die jüngsten zu
	   bekommen. */
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out
}

// triageFertig: wie viele abgeschlossene Vorgänge mitkommen. Fünf sind der
// letzte Arbeitstag eines Agenten; mehr wäre ein Bericht, und ein Bericht
// gehört in den Backlog, nicht in einen Prompt, der bei jeder Nachricht läuft.
const triageFertig = 5

// triageFertigFenster: how many finished tasks are read to find those five
// among tasks from other conversations.
const triageFertigFenster = 50

// triageAufgaben: wie viele offene Vorgänge der Zug zu sehen bekommt. Ein
// Agent mit zweihundert offenen Aufgaben hat ein anderes Problem als die
// Frage, ob diese Nachricht dazugehört.
const triageAufgaben = 25

func alter(t time.Time) string {
	d := time.Since(t)
	switch {
	case d < time.Hour:
		return fmt.Sprintf("%d min old", int(d.Minutes()))
	case d < 48*time.Hour:
		return fmt.Sprintf("%d h old", int(d.Hours()))
	default:
		return fmt.Sprintf("%d days old", int(d.Hours()/24))
	}
}

// triageKontext: wie viele frühere Nachrichten der Zug zu sehen bekommt. Mehr
// kostet Tokens bei jedem „danke"; weniger, und eine Rückfrage steht ohne
// das, worauf sie sich bezieht.
const triageKontext = 10

// rolleVon holt die kurze Selbstbeschreibung des Agenten — Anzeigename und
// Stellenbezeichnung, mehr nicht. Die vollständige Konfiguration gehört in
// den Lauf und nicht in einen Zug, der nur einordnen soll.
func (s *Server) rolleVon(ctx context.Context, agentID uuid.UUID) string {
	a, err := s.Registry.Get(ctx, agentID)
	if err != nil {
		return ""
	}
	return beschreibung(a)
}

// organisationVon is the org chart as the agent's runs get it (#415), for the
// triage. Empty without an orchestrator (a server that does not dispatch).
func (s *Server) organisationVon(ctx context.Context, agentID uuid.UUID) string {
	if s.Orch == nil {
		return ""
	}
	a, err := s.Registry.Get(ctx, agentID)
	if err != nil {
		return ""
	}
	return s.Orch.OrgSectionsForChat(ctx, a)
}

// gegenueberVon describes the person a message came from (#412): name, job
// title, department and responsibilities, as the organisation keeps them —
// so the agent can tell the engineer the branch and the salesperson what it
// means for them. Empty when the person is not known in this organisation.
func (s *Server) gegenueberVon(ctx context.Context, orgID uuid.UUID, email string) string {
	if email == "" || s.Pool == nil {
		return ""
	}
	var name, titel, zustaendig, abteilung string
	err := s.Pool.QueryRow(ctx, `SELECT h.display_name, h.job_title, h.responsibilities, coalesce(d.name, '')
		  FROM humans h LEFT JOIN departments d ON d.id = h.department_id
		 WHERE h.org_id = $1 AND lower(h.email) = lower($2)`, orgID, email).
		Scan(&name, &titel, &zustaendig, &abteilung)
	if err != nil {
		return ""
	}
	teile := []string{name}
	if titel != "" {
		teile = append(teile, "job title: "+titel)
	}
	if abteilung != "" {
		teile = append(teile, "department: "+abteilung)
	}
	if zustaendig != "" {
		teile = append(teile, "responsible for: "+zustaendig)
	}
	return strings.Join(teile, " — ")
}

/* chatStimme puts the chat voice into a turn's frame (#471): the voice the
 * rule chooses for this conversation — the department of the person who
 * wrote, then the agent's chat slot, then the organisation's — its tone, and
 * the "how to speak with us" lines of the departments involved. What it
 * returns is the meta the answer carries, so that the thread says which voice
 * spoke and why. Without voices on this instance the frame stays as it was. */
func (s *Server) chatStimme(ctx context.Context, r *chat.Rahmen, orgID, agentID, convID uuid.UUID, email string) map[string]string {
	if s.Voices == nil {
		return nil
	}
	aud := s.Voices.ConversationAudience(ctx, orgID, convID, email)
	c := s.Voices.Resolve(ctx, orgID, agentID, voice.OccasionChat, aud)
	meta := map[string]string{"voice_reason": c.Reason()}
	if c.Found() {
		if v, err := s.Voices.Get(ctx, orgID, c.VoiceID); err == nil {
			r.Stimme = voice.ChatPrompt(v)
			meta["voice_id"], meta["voice"] = v.ID.String(), v.Name
		}
	}
	r.Ton = s.Voices.ChatToneFor(ctx, orgID, agentID, c).Prompt()
	r.Publikum = voice.AudiencePrompt(c.Notes)
	if len(c.Notes) > 0 {
		var names []string
		for _, n := range c.Notes {
			names = append(names, n.Department)
		}
		meta["audience"] = strings.Join(names, ", ")
	}
	return meta
}

// nameVon is the display name of the person behind an address, for the
// group text (#457). Empty when unknown.
func (s *Server) nameVon(ctx context.Context, orgID uuid.UUID, email string) string {
	if email == "" || s.Pool == nil {
		return ""
	}
	var name string
	_ = s.Pool.QueryRow(ctx, `SELECT display_name FROM humans WHERE org_id = $1 AND lower(email) = lower($2)`,
		orgID, email).Scan(&name)
	return name
}

// seeleVon is the agent's SOUL.md from its current config (#411): how it
// talks is written there, not in its title. Empty when it has none.
func (s *Server) seeleVon(ctx context.Context, agentID uuid.UUID) string {
	cv, err := s.Registry.CurrentConfig(ctx, agentID)
	if err != nil {
		return ""
	}
	return cv.Files["SOUL.md"]
}

func beschreibung(a agents.Agent) string {
	teile := []string{a.DisplayName}
	if a.JobTitle != "" {
		teile = append(teile, a.JobTitle)
	}
	if a.Responsibilities != "" {
		teile = append(teile, a.Responsibilities)
	}
	return strings.Join(teile, " — ")
}

// handleGetTriage says whether this organisation lets its agents decide.
func (s *Server) handleGetTriage(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	mode, err := s.Chat.Mode(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	/* `available` sagt, ob es überhaupt ginge: Ohne Zugangsdaten in der
	   Control Plane bleibt der Schalter ein Schalter ohne Wirkung, und die
	   Oberfläche soll das sagen dürfen, statt ihn anzubieten. */
	writeJSON(w, http.StatusOK, map[string]any{
		"mode":      string(mode),
		"available": llm.Available(r.Context(), s.Secrets, s.Runtimes, p.OrgID),
	})
}

func (s *Server) handleSetTriage(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Mode string `json:"mode"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid body: expected {\"mode\": \"on|off\"}")
		return
	}
	if err := s.Chat.SetMode(r.Context(), p.OrgID, chat.TriageMode(in.Mode)); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"mode": in.Mode})
}

// chatReply is what comes back from a reply: the note always, the task only
// when the reply actually woke somebody, and the message the answer became in
// the conversation the question stands in (#620), so a client can show it
// before its next read.
type chatReply struct {
	Note    backlog.Note  `json:"note"`
	Task    *backlog.Task `json:"task,omitempty"`
	Woken   bool          `json:"woken"`
	Message *chat.Message `json:"message,omitempty"`
}

// handleTaskReply answers one task.
//
// Two things happen, and in this order: the reply is written to the task as a
// note — it belongs to the record whatever else follows — and if the agent was
// waiting for it, the text becomes the resume input and wakes it.
//
// A task nobody is waiting on keeps the note and says so with woken=false.
// That is not an error: somebody wrote something down on a piece of work, and
// the agent will read it on its next run.
//
// The answer then goes into the conversation the question went to (#620):
// the surfaces read only the conversation, and an answer that is only a note
// on the task looked lost under its question.
/* gestoppt refuses a message or a reply to a stopped agent (#414) and says
 * so. It would be written down and never run: the dispatcher takes no task
 * of a stopped agent, nor of any agent while the organisation's kill switch
 * is on. The surfaces hide the composer; this is the guard that holds for
 * every other client too. */
func (s *Server) gestoppt(w http.ResponseWriter, r *http.Request, agentID uuid.UUID) bool {
	var stop bool
	if err := s.Pool.QueryRow(r.Context(), `SELECT a.killed OR o.fleet_killed
		  FROM agents a JOIN organizations o ON o.id = a.org_id WHERE a.id = $1`, agentID).Scan(&stop); err != nil {
		mapErr(w, err)
		return true
	}
	if stop {
		writeErr(w, http.StatusConflict, "the agent is stopped (kill switch) and takes no messages until it is released")
	}
	return stop
}

/* darfAntworten: who answers a task (#440). The roles that may create one by
 * hand, as before — and the responsible person whatever their role: a member
 * of the conversation the task reports to (its question stands there), or
 * the agent's supervisor, to whom a question from elsewhere goes. */
func (s *Server) darfAntworten(ctx context.Context, p identity.Principal, t backlog.Task) bool {
	// Under the scoped access model (FR-004) answering is giving work: Work on
	// the agent decides, and a conversation membership alone does not.
	if acc, m, err := s.accessStore().For(ctx, p.OrgID, p.ID, p.Role, t.AgentID); err != nil {
		return false
	} else if m == access.ModelScoped {
		return acc.Level >= access.Work
	}
	if darfArbeitGeben(p.Role) {
		return true
	}
	if t.ConversationID != nil {
		if c, err := s.Chat.Get(ctx, *t.ConversationID); err == nil && c.Has(chat.Human(p.ID)) {
			return true
		}
	}
	var sup bool
	_ = s.Pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM agents WHERE id = $1 AND supervisor_id = $2)`, t.AgentID, p.ID).Scan(&sup)
	return sup
}

func (s *Server) handleTaskReply(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	t, err := s.Backlog.Get(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	if !s.darfAntworten(r.Context(), p, t) {
		writeErr(w, http.StatusForbidden, "only who may create a task by hand, a member of the conversation the task reports to, or the agent's supervisor answers it")
		return
	}
	if s.gestoppt(w, r, t.AgentID) {
		return
	}
	text, ok := chatText(w, r)
	if !ok {
		return
	}

	if err := s.Backlog.Spoke(r.Context(), id, &p.ID); err != nil {
		mapErr(w, err)
		return
	}
	note, err := s.Backlog.AddNote(r.Context(), id, "human:"+p.Email, text)
	if err != nil {
		mapErr(w, err)
		return
	}

	out := chatReply{Note: note}
	geweckt, err := s.Backlog.Answer(r.Context(), id, p.Email, text)
	switch {
	case err == nil:
		out.Task, out.Woken = &geweckt, true
	case errors.Is(err, backlog.ErrInvalidTransition):
		// nobody was waiting — the note stands
	default:
		mapErr(w, err)
		return
	}
	out.Message = s.antwortZustellen(r.Context(), p, t, text, out.Woken)
	writeJSON(w, http.StatusOK, out)
}

/* antwortZustellen posts an answer to a task into the conversation its
 * question went to (#620), as the person's text message on the task. The
 * conversation is the one the delivered question stands in; before the
 * question is delivered, the one frageZustellen would choose — the task's
 * conversation, or the direct conversation of the agent and its supervisor
 * (the person who answers, when the agent has none). A note on a task that
 * neither came from a conversation nor was waiting on a question stays a
 * note: it opens no conversation.
 *
 * The meta marks it as an answer and the triage state stays empty, so the
 * triage never takes it for a new request: the answer has already woken the
 * task it belongs to. Nothing here fails the reply — the note and the wake
 * stand; a message that cannot be written is logged and left out. */
func (s *Server) antwortZustellen(ctx context.Context, p identity.Principal, t backlog.Task, text string, geweckt bool) *chat.Message {
	meta := map[string]string{"answer_to": t.ID.String()}
	var convID, frage uuid.UUID
	err := s.Pool.QueryRow(ctx, `SELECT conversation_id, id FROM conversation_messages
		WHERE task_id = $1 AND kind = $2 ORDER BY created_at DESC LIMIT 1`, t.ID, chat.MessageQuestion).Scan(&convID, &frage)
	switch {
	case err == nil:
		meta["question"] = frage.String()
	case !errors.Is(err, pgx.ErrNoRows):
		s.Log.Warn("answer: the question's conversation could not be read", "task", t.ID, "err", err)
		return nil
	case t.ConversationID != nil:
		convID = *t.ConversationID
	case geweckt:
		mensch := p.ID
		var sup *uuid.UUID
		_ = s.Pool.QueryRow(ctx, `SELECT h.id FROM agents a JOIN humans h ON h.id = a.supervisor_id AND h.org_id = a.org_id
			WHERE a.id = $1`, t.AgentID).Scan(&sup)
		if sup != nil {
			mensch = *sup
		}
		id, err := s.Chat.Direct(ctx, t.OrgID, chat.Agent(t.AgentID), chat.Human(mensch), nil)
		if err != nil {
			s.Log.Warn("answer: the direct conversation could not be opened", "task", t.ID, "err", err)
			return nil
		}
		convID = id
	default:
		return nil
	}
	m, _, err := s.Chat.Post(ctx, chat.Message{
		ConversationID: convID, AuthorKind: chat.MemberHuman, AuthorID: &p.ID,
		Text: text, Kind: chat.MessageText, TaskID: &t.ID, Meta: meta,
	})
	if err != nil {
		s.Log.Warn("answer: not written into the conversation", "task", t.ID, "err", err)
		return nil
	}
	if gelesen, err := s.Chat.Message(ctx, m.ID); err == nil {
		m = gelesen
	}
	s.chatEreignis(t.OrgID, t.AgentID, convID, "message", map[string]string{"task_id": t.ID.String()})
	return &m
}

// handleMyThreads answers, per agent, how much of the person's direct
// conversation with it they have not read, and its newest line (#378) — the
// alias the per-agent list keeps; GET /conversations is the whole list.
func (s *Server) handleMyThreads(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	list, err := s.Chat.List(r.Context(), p.ID, 0)
	if err != nil {
		mapErr(w, err)
		return
	}
	out := []threadState{}
	for _, c := range list {
		if c.Kind != chat.KindDirect || c.Last == nil {
			continue
		}
		for _, m := range c.Active() {
			if m.Kind != chat.MemberAgent {
				continue
			}
			kind := "answer"
			switch {
			case c.Last.AuthorKind == chat.MemberHuman:
				kind = "message"
			case c.Last.Kind != chat.MessageText:
				kind = c.Last.Kind
			}
			out = append(out, threadState{AgentID: m.ID, Unread: c.Unread, LastAt: c.Last.CreatedAt,
				LastText: push.FirstLine(c.Last.Text, 140), LastKind: kind})
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"threads": out})
}

// threadState is one agent's thread as the per-agent list shows it.
type threadState struct {
	AgentID  uuid.UUID `json:"agent_id"`
	Unread   int       `json:"unread"`
	LastAt   time.Time `json:"last_at"`
	LastText string    `json:"last_text"`
	LastKind string    `json:"last_kind"`
}

// handleThreadRead moves the person's point in their direct conversation
// with the agent forward to the newest entry the reader has shown.
func (s *Server) handleThreadRead(w http.ResponseWriter, r *http.Request) {
	var in struct {
		At time.Time `json:"at"`
	}
	if err := readJSON(r, &in); err != nil || in.At.IsZero() {
		writeErr(w, http.StatusBadRequest, "expected {\"at\": <RFC 3339 time of the newest entry shown>}")
		return
	}
	p := principalFrom(r)
	convID, gibt, err := s.Chat.FindDirect(r.Context(), p.OrgID, chat.Human(p.ID), chat.Agent(agentFrom(r).ID))
	if err != nil {
		mapErr(w, err)
		return
	}
	if gibt {
		moved, err := s.Chat.MarkRead(r.Context(), convID, p.ID, in.At)
		if err != nil {
			mapErr(w, err)
			return
		}
		if moved {
			s.chatEreignis(p.OrgID, agentFrom(r).ID, convID, "read", nil)
		}
	}
	w.WriteHeader(http.StatusNoContent)
}
