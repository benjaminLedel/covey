package doctor

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"covey/internal/config"
	"covey/internal/homestore"
	"covey/internal/notify"
	"covey/internal/runner"
)

// Whether the disk is about to be full (#1052). Homes and their snapshots grow
// for as long as agents work, and the figure stood on a page nobody opens
// before it is too late: then tasks fail with a database error that says
// nothing about its cause.

// DiskLevel is how close a file system is to being full.
type DiskLevel int

const (
	DiskFine DiskLevel = iota
	DiskLow
	DiskCritical
)

// A share alone would warn about 400 free gigabytes on a large volume, an
// amount alone about every small one. Both have to be short.
const (
	diskLowShare, diskLowBytes           = 0.10, 50 << 30
	diskCriticalShare, diskCriticalBytes = 0.04, 15 << 30
)

// LevelOf judges one file system. No figure is no finding.
func LevelOf(total, free int64) DiskLevel {
	if total <= 0 {
		return DiskFine
	}
	share := float64(free) / float64(total)
	switch {
	case share < diskCriticalShare && free < diskCriticalBytes:
		return DiskCritical
	case share < diskLowShare && free < diskLowBytes:
		return DiskLow
	}
	return DiskFine
}

func diskFigure(total, free int64) string {
	return fmt.Sprintf("%s of %s free", humanBytes(free), humanBytes(total))
}

const diskRemedy = "delete snapshots no home needs any more under Installation → Infrastructure → Runners, " +
	"let agents tidy their homes, remove unused docker images and build cache on the host, or enlarge the disk"

func (d *doctor) checkDisk() {
	total, free := homestore.SpaceAt(d.cfg.DataDir)
	switch LevelOf(total, free) {
	case DiskFine:
		if total > 0 {
			d.ok("disk", diskFigure(total, free))
		}
	case DiskLow:
		d.problem("disk", diskFigure(total, free), diskRemedy, false)
	case DiskCritical:
		d.problem("disk", diskFigure(total, free)+" — when it is full, tasks fail and the database stops writing",
			diskRemedy, true)
	}
}

// diskAgain: how long a standing shortage is left alone after a message. It
// gets worse for weeks, and one message a month ago is no longer on anybody's
// mind.
const diskAgain = 14 * 24 * time.Hour

// DiskWatch tells the operator before a file system covey writes to is full:
// the control plane's own, and the disk of every connected runner.
type DiskWatch struct {
	Pool   *pgxpool.Pool
	Notify *notify.Store
	Config config.Config
	// Runners lists the disks of connected remote hosts; nil = none.
	Runners func() []runner.HostDisk
	Log     *slog.Logger
	// Own replaces the look at the own disk in a test.
	Own func() (total, free int64)
}

func (w *DiskWatch) Run(ctx context.Context) {
	t := time.NewTicker(time.Hour)
	defer t.Stop()
	// Not at once: runners connect and report during the first minutes.
	first := time.After(5 * time.Minute)
	for {
		select {
		case <-ctx.Done():
			return
		case <-first:
		case <-t.C:
		}
		if err := w.Once(ctx); err != nil && ctx.Err() == nil {
			w.Log.Warn("disk space not checked", "err", err)
		}
	}
}

// Once looks at every disk and tells where one has become short.
func (w *DiskWatch) Once(ctx context.Context) error {
	own := w.Own
	if own == nil {
		own = func() (int64, int64) { return homestore.SpaceAt(w.Config.DataDir) }
	}
	total, free := own()
	err := w.tell(ctx, uuid.Nil, nil, total, free, func() string {
		return "The disk of this covey installation" + largest(w.Config.DataDir)
	})
	if err != nil || w.Runners == nil {
		return err
	}
	for _, h := range w.Runners() {
		id := h.RunnerID
		if err := w.tell(ctx, h.OrgID, &id, h.TotalBytes, h.FreeBytes, func() string {
			name := ""
			_ = w.Pool.QueryRow(ctx, `SELECT name FROM runners WHERE id=$1`, id).Scan(&name)
			return "The disk of the runner " + name
		}); err != nil {
			return err
		}
	}
	return nil
}

func (w *DiskWatch) tell(ctx context.Context, orgID uuid.UUID, subject *uuid.UUID, total, free int64, what func() string) error {
	kind, word := "", ""
	switch LevelOf(total, free) {
	case DiskFine:
		return nil
	case DiskLow:
		kind, word = notify.KindDiskLow, "is getting full"
	case DiskCritical:
		kind, word = notify.KindDiskCritical, "is almost full"
	}
	var told bool
	if err := w.Pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM notifications
		WHERE (kind = $1 OR kind = $4) AND subject_id IS NOT DISTINCT FROM $2
		  AND created_at > now() - make_interval(secs => $3))`,
		kind, subject, diskAgain.Seconds(), notify.KindDiskCritical).Scan(&told); err != nil || told {
		return err
	}
	return w.Notify.Emit(ctx, notify.Event{OrgID: orgID, Class: notify.ClassOps, Kind: kind, SubjectID: subject,
		Title: fmt.Sprintf("%s %s: %s", what(), word, diskFigure(total, free)),
		Link:  "/infrastructure/runners"})
}

// largest names what takes the most space under the data directory. It walks
// every file, so it is asked only once there is something to tell.
func largest(dir string) string {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return ""
	}
	type part struct {
		name string
		size int64
	}
	var parts []part
	for _, e := range entries {
		if e.IsDir() {
			if size, _ := dirSize(filepath.Join(dir, e.Name())); size > 1<<30 {
				parts = append(parts, part{e.Name(), size})
			}
		}
	}
	if len(parts) == 0 {
		return ""
	}
	sort.Slice(parts, func(i, j int) bool { return parts[i].size > parts[j].size })
	var words []string
	for _, p := range parts[:min(3, len(parts))] {
		words = append(words, p.name+" "+humanBytes(p.size))
	}
	return " (" + strings.Join(words, ", ") + ")"
}
