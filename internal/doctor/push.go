package doctor

import (
	"context"
	"os"
	"strings"

	"github.com/jackc/pgx/v5/pgxpool"

	"covey/internal/settings"
)

// checkPush says how the installation sends push notifications and, when that
// cannot work, why (#489): a relay that is this instance itself, direct mode
// without a service account, relaying for others with nothing to deliver
// with. Read from the settings rows and the environment the way the
// notifier reads them; the stored account is sealed and not opened here —
// that it is set is all the question needs.
func (d *doctor) checkPush(ctx context.Context, pool *pgxpool.Pool) {
	all := map[string]string{}
	rows, err := pool.Query(ctx, `SELECT key, value FROM system_settings WHERE key LIKE 'push.%'`)
	if err != nil {
		d.problem("push", "not readable: "+err.Error(), "", false)
		return
	}
	for rows.Next() {
		var k, v string
		if rows.Scan(&k, &v) == nil {
			all[k] = v
		}
	}
	rows.Close()
	stored := ""
	if strings.TrimSpace(all[settings.PushCredentials]) != "" {
		stored = "set" // a stand-in: sealed, and only its presence matters here
	}
	env := settings.PushEnv{RelayURL: d.cfg.PushRelay, RelayAccept: d.cfg.PushRelayAccept, PublicURL: d.cfg.PublicURL}
	if f := strings.TrimSpace(d.cfg.FCMCredentialsFile); f != "" {
		if raw, err := os.ReadFile(f); err == nil {
			env.Credentials = string(raw)
		}
	}
	p := settings.ResolvePush(all, stored, env)
	switch p.Problem() {
	case settings.PushProblemRelaySelf:
		d.problem("push", "relay mode, and the relay "+p.RelayURL+" is this installation itself — no notification leaves it",
			"upload a service account and choose \"Directly\" under Installation → Push, or name another instance as relay", false)
	case settings.PushProblemNoCredentials:
		d.problem("push", "direct mode without a service account — nothing is sent",
			"upload the service account of the app's Firebase project under Installation → Push, or set COVEY_FCM_CREDENTIALS_FILE", false)
	case settings.PushProblemAcceptWithoutCredentials:
		d.problem("push", "relaying for other installations is on, without a service account to deliver with",
			"upload the service account, or switch relaying for others off", false)
	default:
		switch p.Mode {
		case settings.PushDirect:
			d.ok("push", "direct through Firebase")
		case settings.PushRelay:
			d.ok("push", "through the relay "+p.RelayURL)
		default:
			d.ok("push", "off")
		}
	}
}
