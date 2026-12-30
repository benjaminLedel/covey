package chat

import (
	"context"
	"errors"
	"slices"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

/* Reporting a message and blocking a person (#1033). A report is one person
 * handing one message to whoever answers for the place: the administrators of
 * an organisation, the operators of the installation for a personal workspace,
 * whose only administrator is the person themselves. */

// ReportReasons are what a report can say is wrong.
var ReportReasons = []string{"offensive", "sexual", "dangerous", "false", "other"}

// ReportNoteMax is the longest note a report takes, in characters.
const ReportNoteMax = 1000

// ErrReason: a report without one of ReportReasons.
var ErrReason = errors.New("unknown reason")

// ErrOwnMessage: nobody reports what they wrote themselves.
var ErrOwnMessage = errors.New("your own message cannot be reported")

// ContentReport is a report as the people who deal with it read it.
type ContentReport struct {
	ID           uuid.UUID  `json:"id"`
	OrgID        uuid.UUID  `json:"org_id"`
	MessageID    uuid.UUID  `json:"message_id"`
	AuthorKind   string     `json:"author_kind"`
	AuthorID     *uuid.UUID `json:"author_id,omitempty"`
	AuthorName   string     `json:"author_name"`
	Text         string     `json:"text"`
	ReporterName string     `json:"reporter_name"`
	Reason       string     `json:"reason"`
	Note         string     `json:"note"`
	Status       string     `json:"status"`
	CreatedAt    time.Time  `json:"created_at"`
	ResolvedAt   *time.Time `json:"resolved_at,omitempty"`
	ResolvedBy   string     `json:"resolved_by,omitempty"`
}

// ReportMessage files a report and says whether it is a new one: the same
// person reporting the same message again changes the reason and the note, and
// opens a report that was dealt with.
func (s *Store) ReportMessage(ctx context.Context, m Message, by uuid.UUID, byName, reason, note string) (id uuid.UUID, fresh bool, err error) {
	if !slices.Contains(ReportReasons, reason) {
		return uuid.Nil, false, ErrReason
	}
	if m.By(Human(by)) {
		return uuid.Nil, false, ErrOwnMessage
	}
	// The report a result was told from was in front of the person as well.
	text := m.Text
	if m.Report != "" && m.Report != m.Text {
		text += "\n\n" + m.Report
	}
	err = s.pool.QueryRow(ctx, `INSERT INTO content_reports
		(id, org_id, conversation_id, message_id, author_kind, author_id, author_name, text, reporter_id, reporter_name, reason, note)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)
		ON CONFLICT (message_id, reporter_id) DO UPDATE
		   SET reason = EXCLUDED.reason, note = EXCLUDED.note, status = 'pending', resolved_at = NULL, resolved_by = ''
		RETURNING id, xmax = 0`,
		uuid.New(), m.OrgID, m.ConversationID, m.ID, m.AuthorKind, m.AuthorID, m.AuthorName, text, by, byName, reason, note).
		Scan(&id, &fresh)
	return id, fresh, err
}

const reportCols = `r.id, r.org_id, r.message_id, r.author_kind, r.author_id, r.author_name, r.text, r.reporter_name,
	r.reason, r.note, r.status, r.created_at, r.resolved_at, r.resolved_by`

// Reports are an organisation's, the open ones first, newest first.
func (s *Store) Reports(ctx context.Context, orgID uuid.UUID) ([]ContentReport, error) {
	return s.reports(ctx, `r.org_id = $1`, orgID)
}

// WorkspaceReports are those out of personal workspaces, for the operators.
func (s *Store) WorkspaceReports(ctx context.Context) ([]ContentReport, error) {
	return s.reports(ctx, `EXISTS (SELECT 1 FROM organizations o WHERE o.id = r.org_id AND o.personal_account_id IS NOT NULL)`)
}

func (s *Store) reports(ctx context.Context, where string, args ...any) ([]ContentReport, error) {
	rows, err := s.pool.Query(ctx, `SELECT `+reportCols+` FROM content_reports r WHERE `+where+`
		ORDER BY r.status = 'resolved', r.created_at DESC LIMIT 200`, args...)
	if err != nil {
		return nil, err
	}
	out, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (ContentReport, error) {
		var r ContentReport
		err := row.Scan(&r.ID, &r.OrgID, &r.MessageID, &r.AuthorKind, &r.AuthorID, &r.AuthorName, &r.Text, &r.ReporterName,
			&r.Reason, &r.Note, &r.Status, &r.CreatedAt, &r.ResolvedAt, &r.ResolvedBy)
		return r, err
	})
	if out == nil {
		out = []ContentReport{}
	}
	return out, err
}

// ResolveReport marks a report as dealt with. orgID nil is the operators'
// side: only a report out of a personal workspace.
func (s *Store) ResolveReport(ctx context.Context, id uuid.UUID, orgID *uuid.UUID, by string) error {
	tag, err := s.pool.Exec(ctx, `UPDATE content_reports r SET status = 'resolved', resolved_at = now(), resolved_by = $3
		 WHERE r.id = $1 AND CASE WHEN $2::uuid IS NOT NULL THEN r.org_id = $2
		       ELSE EXISTS (SELECT 1 FROM organizations o WHERE o.id = r.org_id AND o.personal_account_id IS NOT NULL) END`,
		id, orgID, by)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// Block keeps one person of an organisation from another; blocking twice is
// blocking once.
func (s *Store) Block(ctx context.Context, by, whom uuid.UUID) error {
	_, err := s.pool.Exec(ctx, `INSERT INTO human_blocks (blocker_id, blocked_id) VALUES ($1, $2) ON CONFLICT DO NOTHING`, by, whom)
	return err
}

// Unblock takes it back.
func (s *Store) Unblock(ctx context.Context, by, whom uuid.UUID) error {
	_, err := s.pool.Exec(ctx, `DELETE FROM human_blocks WHERE blocker_id = $1 AND blocked_id = $2`, by, whom)
	return err
}

// Blocked are the people a person has blocked.
func (s *Store) Blocked(ctx context.Context, by uuid.UUID) ([]uuid.UUID, error) {
	rows, err := s.pool.Query(ctx, `SELECT blocked_id FROM human_blocks WHERE blocker_id = $1 ORDER BY created_at`, by)
	if err != nil {
		return nil, err
	}
	out, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if out == nil {
		out = []uuid.UUID{}
	}
	return out, err
}

// BlockBetween says whether one of the two has blocked the other, and whether
// it was the first.
func (s *Store) BlockBetween(ctx context.Context, a, b uuid.UUID) (byA, byB bool, err error) {
	err = s.pool.QueryRow(ctx, `SELECT
		EXISTS (SELECT 1 FROM human_blocks WHERE blocker_id = $1 AND blocked_id = $2),
		EXISTS (SELECT 1 FROM human_blocks WHERE blocker_id = $2 AND blocked_id = $1)`, a, b).Scan(&byA, &byB)
	return byA, byB, err
}

// HideBlocked takes what blocked people wrote out of what a reader gets: the
// line stays, marked, without what it said.
func HideBlocked(msgs []Message, blocked []uuid.UUID) {
	if len(blocked) == 0 {
		return
	}
	for i := range msgs {
		if m := &msgs[i]; m.AuthorKind == MemberHuman && m.AuthorID != nil && slices.Contains(blocked, *m.AuthorID) {
			m.Text, m.Attachments, m.Blocked = "", nil, true
		}
	}
}
