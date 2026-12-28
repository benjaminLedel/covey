package messenger

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Telegram is the channel of a Telegram bot. It asks for what is new instead
// of being called, so an instance without a public address has it too.
const Telegram = "telegram"

const telegramAPI = "https://api.telegram.org"

// telegramText is how much of a text one message takes. Telegram counts 4096
// after its markup is read; the rest is left for head and foot.
const telegramText = 3600

type telegram struct {
	base, token string
	http        *http.Client

	mu   sync.Mutex
	name string
}

func newTelegram(base, token string) *telegram {
	if base == "" {
		base = telegramAPI
	}
	// A look waits up to pollWait at Telegram.
	return &telegram{base: base, token: token, http: &http.Client{Timeout: pollWait + 20*time.Second}}
}

func (t *telegram) Name() string { return Telegram }

// bot is what tells one bot from another: the ID in front of the key.
func (t *telegram) bot() string {
	id, _, _ := strings.Cut(t.token, ":")
	return id
}

// send does a request. Its errors never name the address, which has the key in it.
func (t *telegram) send(ctx context.Context, method, contentType string, body io.Reader, out any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, t.base+"/bot"+t.token+"/"+method, body)
	if err != nil {
		return errors.New("telegram: address not usable")
	}
	req.Header.Set("Content-Type", contentType)
	resp, err := t.http.Do(req)
	if err != nil {
		return t.unreachable(ctx, err)
	}
	defer resp.Body.Close()
	var a struct {
		OK          bool            `json:"ok"`
		Result      json.RawMessage `json:"result"`
		Code        int             `json:"error_code"`
		Description string          `json:"description"`
		Parameters  struct {
			RetryAfter int `json:"retry_after"`
		} `json:"parameters"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 8<<20)).Decode(&a); err != nil {
		return fmt.Errorf("telegram: %s answered HTTP %d without a readable body", method, resp.StatusCode)
	}
	if a.OK {
		if out == nil {
			return nil
		}
		return json.Unmarshal(a.Result, out)
	}
	switch {
	case a.Parameters.RetryAfter > 0:
		return Wait{time.Duration(a.Parameters.RetryAfter) * time.Second}
	case a.Code == http.StatusUnauthorized || a.Code == http.StatusNotFound:
		return ErrUnauthorised
	case a.Code == http.StatusForbidden:
		return ErrBlocked
	case a.Code == http.StatusBadRequest:
		return fmt.Errorf("%w: %s", ErrRefused, a.Description)
	}
	return fmt.Errorf("telegram: %s: %d %s", method, a.Code, a.Description)
}

func (t *telegram) unreachable(ctx context.Context, err error) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	var ue *url.Error
	if errors.As(err, &ue) {
		err = ue.Err
	}
	return fmt.Errorf("telegram: not reachable: %w", err)
}

func (t *telegram) call(ctx context.Context, method string, in, out any) error {
	raw, err := json.Marshal(in)
	if err != nil {
		return err
	}
	return t.send(ctx, method, "application/json", bytes.NewReader(raw), out)
}

// Bot answers the bot's name.
func (t *telegram) Bot(ctx context.Context) (string, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.name != "" {
		return t.name, nil
	}
	var me struct {
		Username string `json:"username"`
	}
	if err := t.call(ctx, "getMe", struct{}{}, &me); err != nil {
		return "", err
	}
	t.name = me.Username
	return t.name, nil
}

func (t *telegram) Address(ctx context.Context, code string) (string, error) {
	name, err := t.Bot(ctx)
	if err != nil {
		return "", err
	}
	return "https://t.me/" + url.PathEscape(name) + "?start=" + url.QueryEscape(code), nil
}

func keyboard(buttons []Button) any {
	rows := [][]map[string]string{}
	for _, b := range buttons {
		one := map[string]string{"text": b.Label}
		if b.URL != "" {
			one["url"] = b.URL
		} else {
			one["callback_data"] = b.Data
		}
		rows = append(rows, []map[string]string{one})
	}
	return map[string]any{"inline_keyboard": rows}
}

func (t *telegram) Send(ctx context.Context, chat string, m Out) (string, error) {
	parts := split(m.Text, telegramText)
	var id string
	for i, p := range parts {
		one := Out{Text: p}
		if i == 0 {
			one.Head = m.Head
		}
		if i == len(parts)-1 {
			one.Foot, one.Buttons = m.Foot, m.Buttons
		}
		var sent struct {
			ID int64 `json:"message_id"`
		}
		if err := t.write(ctx, "sendMessage", map[string]any{"chat_id": chat}, one, &sent); err != nil {
			if i > 0 {
				// Half of it stands there already; a second try would repeat it.
				err = fmt.Errorf("%w: part %d of %d: %v", ErrRefused, i+1, len(parts), err)
			}
			return "", err
		}
		id = strconv.FormatInt(sent.ID, 10)
	}
	return id, nil
}

func (t *telegram) Settle(ctx context.Context, chat, id string, m Out) error {
	parts := split(m.Text, telegramText)
	one := Out{Text: parts[len(parts)-1], Foot: m.Foot}
	if len(parts) == 1 {
		one.Head = m.Head
	}
	n, err := strconv.ParseInt(id, 10, 64)
	if err != nil {
		return err
	}
	return t.write(ctx, "editMessageText", map[string]any{"chat_id": chat, "message_id": n}, one, nil)
}

// write sends a text formatted, and plain where Telegram does not take the
// format: the words matter more than how they look.
func (t *telegram) write(ctx context.Context, method string, to map[string]any, m Out, out any) error {
	body := func(text string) map[string]any {
		b := map[string]any{"text": text, "link_preview_options": map[string]bool{"is_disabled": true}}
		for k, v := range to {
			b[k] = v
		}
		if len(m.Buttons) > 0 || method == "editMessageText" {
			b["reply_markup"] = keyboard(m.Buttons)
		}
		return b
	}
	formatted := body(m.html())
	formatted["parse_mode"] = "HTML"
	err := t.call(ctx, method, formatted, out)
	if errors.Is(err, ErrRefused) {
		if e := t.call(ctx, method, body(m.plain()), out); e == nil {
			return nil
		}
	}
	return err
}

func (t *telegram) SendFile(ctx context.Context, chat string, f File) error {
	var b bytes.Buffer
	w := multipart.NewWriter(&b)
	_ = w.WriteField("chat_id", chat)
	part, err := w.CreateFormFile("document", f.Name)
	if err != nil {
		return err
	}
	_, _ = part.Write(f.Data)
	_ = w.Close()
	return t.send(ctx, "sendDocument", w.FormDataContentType(), &b, nil)
}

func (t *telegram) Typing(ctx context.Context, chat string) error {
	return t.call(ctx, "sendChatAction", map[string]string{"chat_id": chat, "action": "typing"}, nil)
}

func (t *telegram) Pressed(ctx context.Context, press, text string) error {
	return t.call(ctx, "answerCallbackQuery", map[string]string{"callback_query_id": press, "text": clip(text, 190)}, nil)
}

func (t *telegram) Fetch(ctx context.Context, ref string, max int64) ([]byte, error) {
	var f struct {
		Path string `json:"file_path"`
		Size int64  `json:"file_size"`
	}
	if err := t.call(ctx, "getFile", map[string]string{"file_id": ref}, &f); err != nil {
		if errors.Is(err, ErrRefused) {
			return nil, ErrTooLarge // Telegram hands bots nothing above 20 MB
		}
		return nil, err
	}
	if f.Size > max {
		return nil, ErrTooLarge
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, t.base+"/file/bot"+t.token+"/"+f.Path, nil)
	if err != nil {
		return nil, errors.New("telegram: file address not usable")
	}
	resp, err := t.http.Do(req)
	if err != nil {
		return nil, t.unreachable(ctx, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("telegram: the file answered HTTP %d", resp.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, max+1))
	if err != nil {
		return nil, t.unreachable(ctx, err)
	}
	if int64(len(data)) > max {
		return nil, ErrTooLarge
	}
	return data, nil
}

type tgFile struct {
	ID   string `json:"file_id"`
	Name string `json:"file_name"`
	MIME string `json:"mime_type"`
	Size int64  `json:"file_size"`
}

type tgUser struct {
	First string `json:"first_name"`
	Last  string `json:"last_name"`
	Lang  string `json:"language_code"`
}

type tgMessage struct {
	ID   int64  `json:"message_id"`
	From tgUser `json:"from"`
	Chat struct {
		ID   int64  `json:"id"`
		Type string `json:"type"`
	} `json:"chat"`
	Text     string     `json:"text"`
	Caption  string     `json:"caption"`
	Group    string     `json:"media_group_id"`
	ReplyTo  *tgMessage `json:"reply_to_message"`
	Document *tgFile    `json:"document"`
	Photo    []tgFile   `json:"photo"`
	Voice    *tgFile    `json:"voice"`
	Audio    *tgFile    `json:"audio"`
	Video    *tgFile    `json:"video"`
}

type tgUpdate struct {
	ID       int64      `json:"update_id"`
	Message  *tgMessage `json:"message"`
	Callback *struct {
		ID      string     `json:"id"`
		From    tgUser     `json:"from"`
		Message *tgMessage `json:"message"`
		Data    string     `json:"data"`
	} `json:"callback_query"`
}

// updates answers what is new behind the cursor and the cursor after it.
func (t *telegram) updates(ctx context.Context, after int64, wait time.Duration) ([]In, int64, error) {
	var list []tgUpdate
	err := t.call(ctx, "getUpdates", map[string]any{"offset": after + 1, "timeout": int(wait.Seconds()),
		"allowed_updates": []string{"message", "callback_query"}}, &list)
	if err != nil {
		return nil, after, err
	}
	var out []In
	for _, u := range list {
		after = max(after, u.ID)
		if in, ok := u.in(); ok {
			out = append(out, in)
		}
	}
	return out, after, nil
}

func (u tgUpdate) in() (In, bool) {
	m, from := u.Message, tgUser{}
	var in In
	switch {
	case u.Callback != nil && u.Callback.Message != nil:
		m, from = u.Callback.Message, u.Callback.From
		in.Press, in.Data = u.Callback.ID, u.Callback.Data
	case m != nil:
		from = m.From
		in.Text, in.Group = m.Text, m.Group
		if in.Text == "" {
			in.Text = m.Caption
		}
		if m.ReplyTo != nil {
			in.ReplyTo = strconv.FormatInt(m.ReplyTo.ID, 10)
		}
		in.Files = m.files()
	default:
		return in, false
	}
	in.Chat, in.ID = strconv.FormatInt(m.Chat.ID, 10), strconv.FormatInt(m.ID, 10)
	in.Name, in.Lang = strings.TrimSpace(from.First+" "+from.Last), from.Lang
	in.Shared = m.Chat.Type != "private"
	return in, true
}

func (m tgMessage) files() []File {
	var out []File
	add := func(f *tgFile, name string, voice bool) {
		if f == nil {
			return
		}
		if f.Name != "" {
			name = f.Name
		}
		out = append(out, File{Name: name, MIME: f.MIME, Ref: f.ID, Size: f.Size, Voice: voice})
	}
	add(m.Document, "file", false)
	if n := len(m.Photo); n > 0 {
		add(&m.Photo[n-1], "photo.jpg", false) // the largest stands last
	}
	add(m.Voice, "voice.ogg", true)
	add(m.Audio, "audio.mp3", false)
	add(m.Video, "video.mp4", false)
	return out
}
