package messenger

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log/slog"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"covey/internal/chat"
)

// pollWait is how long a look waits at the messenger for something new.
const pollWait = 25 * time.Second

// lockKey is the advisory lock of the one process that reads and delivers: a
// messenger hands an update to whoever asks first.
const lockKey = 0x636f76657987

const maxTries = 5

// Service reads what people write in messengers and delivers what agents say.
type Service struct {
	Store
	Host Host
	// Token answers the key of the operator's bot, empty where none is set.
	Token func(ctx context.Context) (string, error)
	Log   *slog.Logger
	// Base is the messenger's address; empty: the real one. Every is the pause
	// between deliveries, Wait how long a look waits. Tests set them.
	Base  string
	Every time.Duration
	Wait  time.Duration

	mu     sync.Mutex
	client *telegram
	hinted map[string]time.Time
}

// New builds the service; Host is set once the server exists.
func New(pool *pgxpool.Pool, token func(context.Context) (string, error), log *slog.Logger) *Service {
	return &Service{Store: Store{Pool: pool}, Token: token, Log: log, Every: 2 * time.Second, Wait: pollWait,
		hinted: map[string]time.Time{}}
}

// telegram is the client of the key set at the moment, nil without one.
func (s *Service) telegram(ctx context.Context) (*telegram, error) {
	token, err := s.Token(ctx)
	if err != nil || token == "" {
		return nil, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.client == nil || s.client.token != token {
		s.client = newTelegram(s.Base, token)
	}
	return s.client, nil
}

// Offered are the channels the operator set up.
func (s *Service) Offered(ctx context.Context) ([]string, error) {
	t, err := s.telegram(ctx)
	if err != nil || t == nil {
		return []string{}, err
	}
	return []string{Telegram}, nil
}

// Status is a channel for the operator: the bot's name, or what is wrong.
func (s *Service) Status(ctx context.Context) (bot, trouble string, err error) {
	t, err := s.telegram(ctx)
	if err != nil || t == nil {
		return "", "", err
	}
	if bot, err = t.Bot(ctx); err != nil {
		return "", err.Error(), nil
	}
	trouble, err = s.Trouble(ctx, Telegram, t.bot())
	return bot, trouble, err
}

// Begin answers the address that links the login's messenger.
func (s *Service) Begin(ctx context.Context, account uuid.UUID, channel string, agent *uuid.UUID, lang, zone string) (string, error) {
	t, err := s.telegram(ctx)
	if err != nil {
		return "", err
	}
	if t == nil || channel != Telegram {
		return "", ErrNotOffered
	}
	partners, err := s.Host.Partners(ctx, account, channel)
	if err != nil {
		return "", err
	}
	if len(partners) == 0 {
		return "", ErrNotOffered
	}
	if agent == nil || partnerOf(partners, *agent) == nil {
		agent = &partners[0].Agent
	}
	code, err := s.NewCode(ctx, account, channel, agent, language(lang), zone)
	if err != nil {
		return "", err
	}
	return t.Address(ctx, code)
}

// Run reads and delivers until ctx ends.
func (s *Service) Run(ctx context.Context) {
	for ctx.Err() == nil {
		if err := s.lead(ctx); err != nil && ctx.Err() == nil {
			s.Log.Warn("messenger: interrupted", "err", err)
		}
		pause(ctx, 5*max(s.Every, 20*time.Millisecond))
	}
}

func pause(ctx context.Context, d time.Duration) {
	select {
	case <-ctx.Done():
	case <-time.After(d):
	}
}

// lead does the work while this process holds the lock, and nothing without it.
func (s *Service) lead(ctx context.Context) error {
	if t, err := s.telegram(ctx); err != nil || t == nil {
		return err
	}
	conn, err := s.Pool.Acquire(ctx)
	if err != nil {
		return err
	}
	defer conn.Release()
	var mine bool
	if err := conn.QueryRow(ctx, `SELECT pg_try_advisory_lock($1)`, int64(lockKey)).Scan(&mine); err != nil || !mine {
		return err
	}
	defer func() {
		end, stop := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer stop()
		if _, err := conn.Exec(end, `SELECT pg_advisory_unlock($1)`, int64(lockKey)); err != nil {
			_ = conn.Conn().Close(end) // the lock goes with the connection
		}
	}()
	ctx, cancel := context.WithCancel(ctx)
	var both sync.WaitGroup
	defer both.Wait()
	defer cancel()
	both.Add(1)
	go func() {
		defer both.Done()
		for ctx.Err() == nil {
			s.receive(ctx)
		}
	}()
	purged, typed := time.Time{}, time.Time{}
	for ctx.Err() == nil {
		// The connection that holds the lock is asked: with it goes the right
		// to go on.
		if _, err := conn.Exec(ctx, `SELECT 1`); err != nil {
			return err
		}
		t, err := s.telegram(ctx)
		if err != nil {
			return err
		}
		if t == nil {
			return nil
		}
		if err := s.Deliver(ctx, t); err != nil && ctx.Err() == nil {
			s.Log.Warn("messenger: nothing delivered", "channel", t.Name(), "err", err)
			pause(ctx, 10*s.Every)
		}
		if time.Since(typed) > 4*time.Second {
			typed = time.Now()
			if chats, err := s.busy(ctx, t.Name()); err == nil {
				for _, c := range chats {
					_ = t.Typing(ctx, c)
				}
			}
		}
		if time.Since(purged) > time.Hour {
			purged = time.Now()
			if err := s.purge(ctx); err != nil {
				s.Log.Warn("messenger: old deliveries not removed", "err", err)
			}
		}
		pause(ctx, s.Every)
	}
	return nil
}

// receive does one look and everything that came of it.
func (s *Service) receive(ctx context.Context) {
	t, err := s.telegram(ctx)
	if err != nil || t == nil {
		pause(ctx, 5*s.Every)
		return
	}
	at, err := s.cursor(ctx, t.Name(), t.bot())
	if err != nil {
		pause(ctx, 5*s.Every)
		return
	}
	in, next, err := t.updates(ctx, at, s.Wait)
	if err == nil && len(in) > 0 && in[len(in)-1].Group != "" {
		// The rest of an album may still be on its way.
		pause(ctx, time.Second)
		var more []In
		if more, next, err = t.updates(ctx, next, 0); err == nil {
			in = append(in, more...)
		} else {
			err = nil
		}
	}
	if err != nil {
		if ctx.Err() != nil {
			return
		}
		_ = s.setCursor(ctx, t.Name(), t.bot(), at, err.Error())
		s.Log.Warn("messenger: nothing read", "channel", t.Name(), "err", err)
		wait := 15 * s.Every
		var w Wait
		if errors.As(err, &w) {
			wait = w.For
		}
		pause(ctx, wait)
		return
	}
	// The cursor moves first: a message lost when the process dies right here is
	// seen by the person, a purchase asked for twice is not.
	if err := s.setCursor(ctx, t.Name(), t.bot(), next, ""); err != nil {
		pause(ctx, 5*s.Every)
		return
	}
	chats := map[string][]In{}
	for _, m := range merge(in) {
		chats[m.Chat] = append(chats[m.Chat], m)
	}
	var all sync.WaitGroup
	slots := make(chan struct{}, 8)
	for _, list := range chats {
		all.Add(1)
		slots <- struct{}{}
		go func() {
			defer func() { <-slots; all.Done() }()
			for _, m := range list {
				one, stop := context.WithTimeout(ctx, time.Minute)
				if err := s.take(one, t, m); err != nil && ctx.Err() == nil {
					s.Log.Warn("messenger: a message was not taken", "channel", t.Name(), "err", err)
				}
				stop()
			}
		}()
	}
	all.Wait()
}

// merge joins what a person sent as one album.
func merge(in []In) []In {
	var out []In
	for _, m := range in {
		if n := len(out) - 1; n >= 0 && m.Group != "" && out[n].Group == m.Group && out[n].Chat == m.Chat {
			out[n].Files = append(out[n].Files, m.Files...)
			out[n].Text = strings.TrimSpace(out[n].Text + "\n" + m.Text)
			continue
		}
		out = append(out, m)
	}
	return out
}

func partnerOf(list []Partner, agent uuid.UUID) *Partner {
	for i := range list {
		if list[i].Agent == agent {
			return &list[i]
		}
	}
	return nil
}

// addressed reads a colleague's name in front of a message: "Mira, …",
// "@Mira …". The longest name wins.
func addressed(list []Partner, text string) (*Partner, string) {
	byLength := make([]*Partner, len(list))
	for i := range list {
		byLength[i] = &list[i]
	}
	sort.SliceStable(byLength, func(a, b int) bool { return len(byLength[a].Name) > len(byLength[b].Name) })
	rest, at := strings.CutPrefix(text, "@")
	for _, p := range byLength {
		if len(rest) < len(p.Name) || p.Name == "" || !strings.EqualFold(rest[:len(p.Name)], p.Name) {
			continue
		}
		after := rest[len(p.Name):]
		if cut := strings.TrimLeft(after, ",: \n"); (at && cut != after) || strings.HasPrefix(after, ",") || strings.HasPrefix(after, ":") {
			return p, strings.TrimSpace(cut)
		}
	}
	return nil, text
}

func (s *Service) tell(ctx context.Context, t Channel, chat, text string, buttons ...Button) error {
	_, err := t.Send(ctx, chat, Out{Text: text, Buttons: buttons})
	return err
}

// hint tells a chat nobody is linked to how to link, once an hour at most.
func (s *Service) hint(ctx context.Context, t Channel, in In, key string) error {
	s.mu.Lock()
	if len(s.hinted) > 10_000 {
		clear(s.hinted)
	}
	again := time.Since(s.hinted[in.Chat]) < time.Hour
	if !again {
		s.hinted[in.Chat] = time.Now()
	}
	s.mu.Unlock()
	if again {
		return nil
	}
	return s.tell(ctx, t, in.Chat, word(language(in.Lang), key))
}

func (s *Service) take(ctx context.Context, t Channel, in In) error {
	if in.Shared {
		return s.hint(ctx, t, in, "shared")
	}
	command, rest, _ := strings.Cut(strings.TrimSpace(in.Text), " ")
	if command == "/start" && strings.TrimSpace(rest) != "" {
		return s.link(ctx, t, in, strings.TrimSpace(rest))
	}
	l, err := s.byChat(ctx, t.Name(), in.Chat)
	if err != nil {
		return err
	}
	if l == nil {
		if in.Press != "" {
			_ = t.Pressed(ctx, in.Press, "")
		}
		return s.hint(ctx, t, in, "unknown")
	}
	partners, err := s.Host.Partners(ctx, l.Account, l.Channel)
	if err != nil {
		return err
	}
	if in.Press != "" {
		return s.press(ctx, t, l, partners, in)
	}
	switch command {
	case "/start", "/help":
		return s.tell(ctx, t, in.Chat, word(l.Lang, "help"))
	case "/agents":
		return s.choose(ctx, t, l, partners)
	case "/unlink":
		if err := s.Unlink(ctx, l.Account, l.Channel); err != nil {
			return err
		}
		return s.tell(ctx, t, in.Chat, word(l.Lang, "unlinked"))
	}
	if strings.TrimSpace(in.Text) == "" && len(in.Files) == 0 {
		return nil // a sticker, somebody's location
	}
	if len(partners) == 0 {
		return s.tell(ctx, t, in.Chat, word(l.Lang, "nobody"))
	}
	var to *Partner
	var replyTo *uuid.UUID
	if in.ReplyTo != "" {
		r, err := s.sent(ctx, l, in.ReplyTo)
		if err != nil {
			return err
		}
		if r != nil && r.Kind == "message" {
			if to = partnerOf(partners, r.Agent); to != nil {
				replyTo = &r.Subject
			}
		}
	}
	if to == nil {
		if named, text := addressed(partners, in.Text); named != nil {
			to, in.Text = named, text
			if err := s.setAgent(ctx, l, to.Agent); err != nil {
				return err
			}
		}
	}
	if to == nil && l.Agent != nil {
		to = partnerOf(partners, *l.Agent)
	}
	if to == nil && len(partners) == 1 {
		to = &partners[0]
	}
	if to == nil {
		return s.choose(ctx, t, l, partners)
	}
	_, err = s.say(ctx, t, l, Said{Partner: *to, Text: in.Text, ReplyTo: replyTo}, in.Files)
	return err
}

// say hands a message to covey; taken: it is in the conversation.
func (s *Service) say(ctx context.Context, t Channel, l *Link, said Said, files []File) (taken bool, err error) {
	said.Channel, said.Lang, said.Zone = l.Channel, l.Lang, l.Zone
	_ = t.Typing(ctx, l.Chat)
	var total int64
	for _, f := range files {
		data, err := t.Fetch(ctx, f.Ref, chat.MaxAttachmentBytes-total)
		if err == nil {
			total += int64(len(data))
			err = chat.CheckAttachments(len(said.Files)+1, total)
			if err != nil {
				err = ErrTooLarge
			}
		}
		if errors.Is(err, ErrTooLarge) {
			return false, s.tell(ctx, t, l.Chat, word(l.Lang, "tooLarge"))
		}
		if err != nil {
			_ = s.tell(ctx, t, l.Chat, word(l.Lang, "failed"))
			return false, err
		}
		f.Data = data
		if f.Voice {
			if text := s.Host.Transcribe(ctx, said.Partner, f, l.Lang); text != "" {
				said.Text = strings.TrimSpace(said.Text + "\n" + text)
				continue
			}
		}
		said.Files = append(said.Files, f)
	}
	if strings.TrimSpace(said.Text) == "" && len(said.Files) == 0 {
		return false, nil
	}
	err = s.Host.Say(ctx, said)
	key := "failed"
	switch {
	case err == nil:
		return true, nil
	case errors.Is(err, ErrStopped):
		key, err = "stopped", nil
	case errors.Is(err, ErrUnreachable):
		key, err = "unreachable", nil
	case errors.Is(err, ErrFiles):
		key = "files"
	}
	_ = s.tell(ctx, t, l.Chat, word(l.Lang, key, "name", said.Name))
	return false, err
}

func (s *Service) link(ctx context.Context, t Channel, in In, code string) error {
	l, err := s.redeem(ctx, t.Name(), code, in.Chat, clip(in.Name, 100))
	if err != nil {
		return err
	}
	if l == nil {
		return s.tell(ctx, t, in.Chat, word(language(in.Lang), "expired"))
	}
	// Whose login it is stands in the answer: somebody who was sent a stranger's
	// code sees whom they would be writing as.
	var email string
	if err := s.Pool.QueryRow(ctx, `SELECT email FROM accounts WHERE id=$1`, l.Account).Scan(&email); err != nil {
		return err
	}
	partners, err := s.Host.Partners(ctx, l.Account, l.Channel)
	if err != nil {
		return err
	}
	if err := s.tell(ctx, t, in.Chat, word(l.Lang, "linked", "email", email)); err != nil {
		return err
	}
	if l.Agent != nil {
		if p := partnerOf(partners, *l.Agent); p != nil {
			return s.tell(ctx, t, in.Chat, word(l.Lang, "now", "name", p.Name))
		}
	}
	return s.choose(ctx, t, l, partners)
}

// choose offers the agents as buttons.
func (s *Service) choose(ctx context.Context, t Channel, l *Link, partners []Partner) error {
	if len(partners) == 0 {
		return s.tell(ctx, t, l.Chat, word(l.Lang, "nobody"))
	}
	orgs := map[string]bool{}
	for _, p := range partners {
		orgs[p.Org] = true
	}
	var buttons []Button
	for _, p := range partners[:min(len(partners), 30)] {
		label := p.Name
		if len(orgs) > 1 {
			label += " (" + p.Org + ")"
		}
		buttons = append(buttons, Button{Label: clip(label, 60), Data: "p:" + hex.EncodeToString(p.Agent[:])})
	}
	return s.tell(ctx, t, l.Chat, word(l.Lang, "which"), buttons...)
}

func (s *Service) press(ctx context.Context, t Channel, l *Link, partners []Partner, in In) error {
	kind, rest, _ := strings.Cut(in.Data, ":")
	switch kind {
	case "p":
		raw, _ := hex.DecodeString(rest)
		id, err := uuid.FromBytes(raw)
		p := partnerOf(partners, id)
		if err != nil || p == nil {
			return t.Pressed(ctx, in.Press, word(l.Lang, "unreachable", "name", ""))
		}
		if err := s.setAgent(ctx, l, id); err != nil {
			return err
		}
		_ = t.Pressed(ctx, in.Press, "")
		return s.tell(ctx, t, l.Chat, word(l.Lang, "now", "name", p.Name))
	case "s", "a":
		r, err := s.sent(ctx, l, in.ID)
		if err != nil {
			return err
		}
		if r == nil || !r.Open || (r.Kind == "approval") != (kind == "a") {
			return t.Pressed(ctx, in.Press, word(l.Lang, "settled"))
		}
		if kind == "a" {
			return s.decide(ctx, t, l, in.Press, r.Subject, rest == "y")
		}
		var list []string
		_ = json.Unmarshal([]byte(r.Suggestions), &list)
		n, err := strconv.Atoi(rest)
		p := partnerOf(partners, r.Agent)
		if err != nil || n < 0 || n >= len(list) || p == nil {
			return t.Pressed(ctx, in.Press, word(l.Lang, "settled"))
		}
		// Settled by whoever comes first: a second press finds it taken.
		if first, err := s.pressed(ctx, l, in.ID, false); err != nil || !first {
			_ = t.Pressed(ctx, in.Press, word(l.Lang, "settled"))
			return err
		}
		_ = t.Pressed(ctx, in.Press, list[n])
		said := Said{Partner: *p, Text: list[n]}
		if r.MessageKind == chat.MessageQuestion {
			said.ReplyTo = &r.Subject
		}
		taken, err := s.say(ctx, t, l, said, nil)
		if !taken {
			_, _ = s.pressed(ctx, l, in.ID, true)
		}
		return err
	}
	return t.Pressed(ctx, in.Press, "")
}

// pressed takes a delivery's buttons for one press; back gives them back when
// nothing came of it. The delivery stays open: once what it asked is settled,
// the next round rewrites the message.
func (s *Service) pressed(ctx context.Context, l *Link, external string, back bool) (bool, error) {
	from, to := "sent", "pressed"
	if back {
		from, to = to, from
	}
	tag, err := s.Pool.Exec(ctx, `UPDATE messenger_sent SET state=$5 WHERE channel=$1 AND chat_id=$2 AND external_id=$3 AND open AND state=$4`,
		l.Channel, l.Chat, external, from, to)
	return tag.RowsAffected() == 1, err
}

// decide does what a button under an approval says, after asking again
// everything that was true when it was sent.
func (s *Service) decide(ctx context.Context, t Channel, l *Link, press string, approval uuid.UUID, yes bool) error {
	list, err := s.items(ctx, (*item).approval, `SELECT `+itemLink+approvalCols+hereJoin+approvalJoin+`
		WHERE l.channel=$1 AND l.chat_id=$2 AND ap.id=$3 AND ap.status='pending'`, l.Channel, l.Chat, approval)
	if err != nil {
		return err
	}
	if len(list) == 0 {
		return t.Pressed(ctx, press, word(l.Lang, "settled"))
	}
	i := list[0]
	if _, whole := i.approvalText(); !whole || !i.MayApprove || !s.Host.MayDecide(ctx, i.Seat, approval) {
		return t.Pressed(ctx, press, word(l.Lang, "inCovey"))
	}
	if err := s.Host.Decide(ctx, i.Seat, approval, yes); err != nil {
		_ = t.Pressed(ctx, press, word(l.Lang, "failed"))
		return err
	}
	return t.Pressed(ctx, press, word(l.Lang, decided(yes)))
}

func decided(yes bool) string {
	if yes {
		return "approved"
	}
	return "denied"
}

// Deliver sends what is due and closes what was settled elsewhere.
func (s *Service) Deliver(ctx context.Context, t Channel) error {
	list, err := s.due(ctx, t.Name())
	if err != nil {
		return err
	}
	for _, i := range list {
		if err := s.deliver(ctx, t, i); err != nil {
			return err
		}
	}
	if list, err = s.settled(ctx, t.Name()); err != nil {
		return err
	}
	for _, i := range list {
		out, _, err := s.out(ctx, i, true)
		if err == nil {
			err = t.Settle(ctx, i.Chat, i.External, out)
		}
		var w Wait
		if errors.As(err, &w) || errors.Is(err, ErrUnauthorised) || ctx.Err() != nil {
			return err
		}
		if err != nil && !errors.Is(err, ErrRefused) {
			s.Log.Info("messenger: a settled message keeps its buttons", "channel", t.Name(), "err", err)
		}
		if err := s.mark(ctx, i, "sent", i.External, false, 0); err != nil {
			return err
		}
	}
	return nil
}

func (s *Service) deliver(ctx context.Context, t Channel, i item) error {
	tries, err := s.claim(ctx, i)
	if err != nil || tries == 0 {
		return err
	}
	out, open, err := s.out(ctx, i, false)
	if err != nil {
		return s.mark(ctx, i, "failed", "", false, 0)
	}
	id, err := t.Send(ctx, i.Chat, out)
	var w Wait
	switch {
	case err == nil:
		if err := s.mark(ctx, i, "sent", id, open, 0); err != nil {
			return err
		}
		s.files(ctx, t, i)
		return nil
	case errors.Is(err, ErrBlocked):
		return s.Unlink(ctx, i.Account, i.Channel)
	case errors.Is(err, ErrRefused):
		s.Log.Warn("messenger: a message was refused", "channel", t.Name(), "kind", i.Kind, "err", err)
		return s.mark(ctx, i, "failed", "", false, 0)
	case errors.As(err, &w):
		if e := s.mark(ctx, i, "retry", "", false, w.For); e != nil {
			return e
		}
		return err
	}
	state := "retry"
	if tries >= maxTries {
		state = "failed"
	}
	// ctx may be what ended the sending.
	end, stop := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
	defer stop()
	if e := s.mark(end, i, state, "", false, time.Duration(tries)*10*time.Second); e != nil {
		return e
	}
	return err
}

func (s *Service) files(ctx context.Context, t Channel, i item) {
	store := chat.New(s.Pool)
	for _, id := range i.Files {
		a, err := store.Attachment(ctx, id)
		if err == nil {
			err = t.SendFile(ctx, i.Chat, File{Name: a.Name, MIME: a.MIME, Data: a.Data})
		}
		if err != nil {
			s.Log.Warn("messenger: a file was not delivered", "channel", t.Name(), "err", err)
			_ = s.tell(ctx, t, i.Chat, word(i.Lang, "fileInCovey", "file", a.Name))
		}
	}
}

// out is how an item reads in the messenger, and whether it stays open.
func (s *Service) out(ctx context.Context, i item, done bool) (Out, bool, error) {
	out := Out{Head: i.Agent, Text: i.Text}
	var links []Button
	if base := s.Host.Address(ctx); strings.HasPrefix(base, "https://") {
		links = []Button{{Label: word(i.Lang, "open"), URL: base + "/team/" + url.PathEscape(i.AgentID.String())}}
	}
	if i.Kind == "approval" {
		text, whole := i.approvalText()
		out.Text = word(i.Lang, "approval") + "\n\n" + text
		switch {
		case done:
			out.Foot = word(i.Lang, decided(i.Status == "approved"))
			return out, false, nil
		case whole && i.MayApprove && s.Host.MayDecide(ctx, i.Seat, i.Subject):
			out.Buttons = []Button{{Label: word(i.Lang, "approve"), Data: "a:y"}, {Label: word(i.Lang, "deny"), Data: "a:n"}}
		default:
			out.Foot, out.Buttons = word(i.Lang, "inCovey"), links
		}
		return out, true, nil
	}
	question := i.MessageKind == chat.MessageQuestion
	if done {
		if question {
			out.Foot = word(i.Lang, "answered")
		}
		return out, false, nil
	}
	// What is personal is entered in covey: a login, one's details, an account,
	// a look at the agent's screen, a configuration.
	for _, k := range []string{chat.MetaLogin, chat.MetaDetails, chat.MetaConnect, chat.MetaBrowser} {
		if question && i.Meta[k] != "" {
			out.Foot, out.Buttons = word(i.Lang, "inCovey"), links
			return out, true, nil
		}
	}
	if i.MessageKind == "config_proposal" {
		out.Foot, out.Buttons = word(i.Lang, "inCovey"), links
		return out, false, nil
	}
	var list []string
	_ = json.Unmarshal([]byte(i.Meta[chat.MetaSuggestions]), &list)
	if i.Waits {
		for n, text := range list {
			out.Buttons = append(out.Buttons, Button{Label: text, Data: "s:" + strconv.Itoa(n)})
		}
	}
	open := question || len(out.Buttons) > 0
	if i.Report {
		out.Buttons = append(out.Buttons, links...)
	}
	if strings.TrimSpace(out.Text) == "" {
		out.Text = "…"
	}
	return out, open, nil
}

// approvalText is what an approval is about, and whether that is all of it.
// What a person cannot see in full they do not approve here, and nothing that
// pays.
func (i item) approvalText() (string, bool) {
	var b strings.Builder
	b.WriteString("**" + i.Action + "**")
	whole := !strings.HasSuffix(i.Action, ":pay")
	var params map[string]any
	if json.Unmarshal(i.Params, &params) != nil {
		return b.String(), false
	}
	keys := make([]string, 0, len(params))
	for k := range params {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		v, ok := params[k].(string)
		if !ok {
			raw, _ := json.Marshal(params[k])
			v = string(raw)
		}
		if len([]rune(v)) > 800 {
			v, whole = clip(v, 800), false
		}
		// Only our own marks: nothing in the value formats itself away.
		b.WriteString("\n" + k + ":\n```\n" + strings.ReplaceAll(v, "```", "'''") + "\n```")
	}
	if len([]rune(b.String())) > telegramText-200 {
		return clip(b.String(), telegramText-200), false
	}
	return b.String(), whole
}
