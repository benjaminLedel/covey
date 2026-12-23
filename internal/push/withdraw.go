package push

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"regexp"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/chat"
)

// A notification is over once its conversation was read or its decision made,
// wherever that happened (#930). Every one that goes out carries an ID; what
// a person was told is kept in push_shown, and once it is settled their
// devices get a silent message naming the IDs to take back, with the number
// that is still unread.

// MaxWithdraw is how many notifications one silent message takes back. It
// keeps the message within what Apple, Google and the relay carry.
const MaxWithdraw = 50

var shownID = regexp.MustCompile(`^[0-9a-f]{16}$`)

// NoticeID is the ID a notification of an entry carries: a digest of the
// ledger's key, which names nothing of the entry.
func NoticeID(key string) string {
	sum := sha256.Sum256([]byte(key))
	return hex.EncodeToString(sum[:8])
}

func validIDs(ids []string) bool {
	if len(ids) > MaxWithdraw {
		return false
	}
	for _, id := range ids {
		if !shownID.MatchString(id) {
			return false
		}
	}
	return true
}

// silentMessage is the message that takes notifications back. Nothing of it
// is shown: the app does the work when the system wakes it.
func silentMessage(m Message) map[string]any {
	ids := strings.Join(m.Withdraw, ",")
	if m.Platform == "android" {
		return map[string]any{
			"token":   m.Token,
			"data":    map[string]string{"withdraw": ids},
			"android": map[string]any{"priority": "normal"},
		}
	}
	// Apple takes a background message only without alert, badge and sound in
	// aps and with priority 5; the number stands beside it for the app.
	return map[string]any{
		"token": m.Token,
		"apns": map[string]any{
			"headers": map[string]string{"apns-priority": "5", "apns-push-type": "background"},
			"payload": map[string]any{
				"aps":      map[string]any{"content-available": 1},
				"withdraw": ids, "unread": m.Badge,
			},
		},
	}
}

// remember keeps that the person was told of ev.
func (n *Notifier) remember(ctx context.Context, human uuid.UUID, ev event) error {
	source := ev.source
	if source == "" {
		source = "msg"
	}
	var conversation *uuid.UUID
	if ev.conversationID != uuid.Nil {
		conversation = &ev.conversationID
	}
	_, err := n.Pool.Exec(ctx, `INSERT INTO push_shown (human_id, key, source, conversation_id, subject_id, step, entry_at)
		VALUES ($1, $2, $3, $4, $5, $6, $7) ON CONFLICT DO NOTHING`,
		human, ev.key, source, conversation, ev.subject, ev.step, ev.at)
	return err
}

// withdraw takes back what is settled and answers how many silent messages
// went out. The rows go first, in one statement: two processes never take
// the same one, and a message that fails is not repeated — the app settles
// the rest when it is opened.
func (n *Notifier) withdraw(ctx context.Context, sender Sender) (int, error) {
	rows, err := n.Pool.Query(ctx, `DELETE FROM push_shown s
	 WHERE (s.source = 'msg' AND (
	           NOT EXISTS (SELECT 1 FROM conversation_members cm
	                WHERE cm.conversation_id = s.conversation_id AND cm.member_kind = 'human'
	                  AND cm.member_id = s.human_id AND cm.left_at IS NULL
	                  AND (cm.last_read_at IS NULL OR cm.last_read_at < s.entry_at))
	        OR EXISTS (SELECT 1 FROM conversation_messages m
	                WHERE m.conversation_id = s.conversation_id AND m.author_kind = 'human'
	                  AND m.author_id = s.human_id AND m.created_at > s.entry_at)))
	    OR (s.source = 'approval' AND NOT EXISTS (SELECT 1 FROM approvals a
	                WHERE a.id = s.subject_id AND a.status = 'pending'))
	    OR (s.source = 'item' AND NOT EXISTS (SELECT 1 FROM improvement_items i
	                WHERE i.id = s.subject_id AND i.status = 'pending'))
	    OR (s.source = 'workflow' AND NOT EXISTS (SELECT 1 FROM workflow_runs r
	                WHERE r.id = s.subject_id AND r.state = 'waiting' AND r.step = s.step AND r.since = s.entry_at))
	 RETURNING s.human_id, s.key`)
	if err != nil {
		return 0, err
	}
	settled := map[uuid.UUID][]string{}
	for rows.Next() {
		var human uuid.UUID
		var key string
		if err := rows.Scan(&human, &key); err != nil {
			rows.Close()
			return 0, err
		}
		settled[human] = append(settled[human], NoticeID(key))
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return 0, err
	}
	sent := 0
	conversations := chat.New(n.Pool)
	for human, ids := range settled {
		devices, err := n.devices(ctx, human)
		if err != nil {
			return sent, err
		}
		badge, _ := conversations.Unread(ctx, human)
		for _, d := range devices {
			if !d.withdraws {
				continue
			}
			for from := 0; from < len(ids); from += MaxWithdraw {
				m := Message{Token: d.token, Platform: d.platform, Environment: d.env, Badge: badge,
					Withdraw: ids[from:min(from+MaxWithdraw, len(ids))]}
				if n.deliver(ctx, sender, m, "withdraw") {
					sent++
				}
			}
		}
	}
	return sent, nil
}

// deliver sends one message and forgets a device that is gone.
func (n *Notifier) deliver(ctx context.Context, sender Sender, m Message, kind string) bool {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	switch err := sender.Send(ctx, m); {
	case errors.Is(err, ErrGone):
		_, _ = n.Pool.Exec(ctx, `DELETE FROM push_devices WHERE token=$1`, m.Token)
	case err != nil:
		if n.Log != nil {
			n.Log.Warn("push: not delivered", "kind", kind, "err", err)
		}
	default:
		return true
	}
	return false
}
