package doctor

import (
	"context"
	"fmt"
	"strings"

	"github.com/jackc/pgx/v5/pgxpool"
)

// checkRunnerEgress names the registered runners whose sandboxes are not kept
// to their allowlists (#448). The egress line above speaks for the control
// plane's own sandboxes; a registered runner enforces on its host, or does
// not, and says which when it connects. A runner that never connected runs
// nothing and is left out.
func (d *doctor) checkRunnerEgress(ctx context.Context, pool *pgxpool.Pool) {
	rows, err := pool.Query(ctx, `SELECT r.name, o.name, r.egress FROM runners r
		JOIN organizations o ON o.id = r.org_id
		WHERE r.kind = 'remote' AND r.last_seen_at IS NOT NULL
		ORDER BY o.name, r.name`)
	if err != nil {
		return
	}
	defer rows.Close()
	var off, silent []string
	total := 0
	for rows.Next() {
		var name, org, egress string
		if rows.Scan(&name, &org, &egress) != nil {
			continue
		}
		total++
		who := fmt.Sprintf("%s (%s)", name, org)
		switch egress {
		case "network", "proxy":
		case "off":
			off = append(off, who)
		default:
			silent = append(silent, who)
		}
	}
	if total == 0 {
		return
	}
	if len(off) > 0 {
		d.problem("runner egress", "NOT enforced on "+strings.Join(off, ", ")+" — sandboxes there reach any host",
			"egress_enforce = true in the runner's config (or COVEY_EGRESS_ENFORCE), then restart it", false)
	}
	if len(silent) > 0 {
		d.problem("runner egress", "unknown on "+strings.Join(silent, ", ")+" — a build too old to say whether it enforces",
			"update the runner (`covey-runner update`, or plan it in the runner view)", false)
	}
	if len(off) == 0 && len(silent) == 0 {
		d.ok("runner egress", fmt.Sprintf("enforced on all %d registered runner(s)", total))
	}
}
