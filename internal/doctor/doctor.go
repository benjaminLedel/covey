// Package doctor answers, for one installation, what a restart or an upgrade
// would run into — before it does.
//
// Its own package because it has two callers and they are the point: `covey
// doctor` for whoever is at a shell before the restart, and the platform
// administration for whoever operates this instance through a browser. The
// agent config lint learned the same lesson earlier: a subcommand nobody runs
// is a check that effectively does not exist.
//
// Everything in here reads. Nothing changes state.
package doctor

import (
	"cmp"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"covey/internal/agents"
	"covey/internal/config"
	"covey/internal/db"
	"covey/internal/homestore"
	"covey/internal/marketplace"
	"covey/internal/runner"
	runnerstore "covey/internal/runner/store"
	"covey/internal/sandbox"
	"covey/internal/settings"
	orgworkplaces "covey/internal/workplaces"
	"covey/migrations"
)

// Finding is one answer. Blocking = an agent cannot work until this is fixed;
// everything else is worth knowing but not in the way.
type Finding struct {
	OK       bool   `json:"ok"`
	Blocking bool   `json:"blocking"`
	What     string `json:"what"`
	Detail   string `json:"detail"`
	Remedy   string `json:"remedy,omitempty"`
}

// Report is what one pass found.
type Report struct {
	Findings []Finding `json:"findings"`
	// Blocking counts the findings that keep agents from working — the figure
	// a deploy script and a page header both want.
	Blocking int `json:"blocking"`
}

// Run performs all checks against its own database connection — the shape the
// CLI needs, which has no pool yet.
func Run(ctx context.Context, cfg config.Config) Report {
	d := &doctor{cfg: cfg}
	pool, err := db.Connect(ctx, cfg.DatabaseURL)
	if err != nil {
		d.problem("database", "not reachable: "+err.Error(),
			"check COVEY_DATABASE_URL and whether Postgres is running", true)
		return d.report()
	}
	defer pool.Close()
	return RunWith(ctx, cfg, pool)
}

// RunWith performs them against an existing pool — the shape the control plane
// needs, which has one.
func RunWith(ctx context.Context, cfg config.Config, pool *pgxpool.Pool) Report {
	d := &doctor{cfg: cfg}
	d.ok("database", "reachable")
	d.check(ctx, pool)
	return d.report()
}

type doctor struct {
	cfg      config.Config
	findings []Finding
}

func (d *doctor) report() Report {
	out := Report{Findings: d.findings}
	for _, f := range d.findings {
		if f.Blocking {
			out.Blocking++
		}
	}
	return out
}

func (d *doctor) add(f Finding) { d.findings = append(d.findings, f) }

func (d *doctor) ok(what, detail string) {
	d.add(Finding{OK: true, What: what, Detail: detail})
}

func (d *doctor) problem(what, detail, remedy string, blocking bool) {
	d.add(Finding{Blocking: blocking, What: what, Detail: detail, Remedy: remedy})
}

func (d *doctor) check(ctx context.Context, pool *pgxpool.Pool) {
	// The order matters: with migrations still pending, the columns the checks
	// below read do not exist yet. Saying "not answerable until the migrations
	// have run" is the honest answer — leaking a Postgres error about a missing
	// column would send the reader after the wrong thing entirely.
	migrated := d.checkMigrations(ctx, pool)
	if !migrated {
		d.add(Finding{What: "the rest",
			Detail: "answerable once the migrations have run — start `covey serve` once, then ask again"})
		d.checkEgress(ctx)
		return
	}
	d.checkImages(ctx, pool)
	d.checkWorkplaceNames(ctx, pool)
	d.checkHomeStore(ctx, pool)
	d.checkDisk()
	d.checkEgress(ctx)
	d.checkRunners(ctx, pool)
	d.checkRunnerEgress(ctx, pool)
	d.checkEngines(ctx, pool)
	d.checkAccounts(ctx, pool)
	d.checkSiteAddress(ctx, pool)
	d.checkPush(ctx, pool)
}

// checkMigrations says what a restart is about to do to the database — the one
// moment somebody would want a backup.
func (d *doctor) checkMigrations(ctx context.Context, pool *pgxpool.Pool) bool {
	pending, err := db.Pending(ctx, pool, migrations.FS)
	if err != nil {
		d.problem("migrations", "not readable: "+err.Error(), "", false)
		return false
	}
	if len(pending) == 0 {
		d.ok("migrations", "up to date")
		return true
	}
	// Named individually while they still fit on a screen — that is the upgrade
	// case, and there the names are what somebody looks up. A fresh database
	// has all of them, and listing fifty-six is a wall nobody reads.
	detail := fmt.Sprintf("%d pending: %s", len(pending), strings.Join(pending, ", "))
	remedy := "they run by themselves at the next `covey serve` — take a database backup first"
	if len(pending) > 8 {
		detail = fmt.Sprintf("%d pending (%s … %s)", len(pending), pending[0], pending[len(pending)-1])
		remedy = "a database this far behind is usually an empty one — `covey bootstrap` sets it up"
	}
	d.problem("migrations", detail, remedy, false)
	return false
}

// checkWorkplaceNames finds the one collision an upgrade can produce silently.
//
// A published profile's name beats an organisation's own of the same name when
// an agent's workplace is resolved (runner.Pool.imageFor), and that order is
// deliberate: which image a name means must not depend on who looks first.
// Creating an own workplace under a published name is refused for the same
// reason. What cannot be refused is the other direction — a name somebody chose
// last month and the project publishes this month. Since the role workplaces
// exist (`dev-flutter`, `dev-php`, `dev-web`, #112), that is no longer
// hypothetical, and the agent would start a different image than the one that
// was registered, without anything saying so.
//
// Not blocking: the agents work, they just work somewhere else than intended.
func (d *doctor) checkWorkplaceNames(ctx context.Context, pool *pgxpool.Pool) {
	own, err := orgworkplaces.AllImages(ctx, pool)
	if err != nil {
		d.problem("own workplaces", "not readable: "+err.Error(), "", false)
		return
	}
	var collided int
	for name, image := range own {
		prof, published := sandbox.Get(name)
		if !published {
			continue
		}
		collided++
		d.problem("workplace "+name,
			fmt.Sprintf("an own workplace carries the name of a published profile — agents in it start %s, not %s",
				prof.Image, image),
			"register your image under a free name, move the agents to it, then delete this one",
			false)
	}
	if collided == 0 && len(own) > 0 {
		d.ok("own workplaces", fmt.Sprintf("%d, none of them on a published name", len(own)))
	}
}

// checkImages is the one that bites at an upgrade: the image an agent is
// pointed at may not exist on this host. Asked per image in use, so the answer
// names how many agents are waiting on it.
func (d *doctor) checkImages(ctx context.Context, pool *pgxpool.Pool) {
	registry := agents.NewRegistry(pool)
	wanted, err := registry.SandboxImagesInUse(ctx)
	if err != nil {
		d.problem("sandbox images", "not readable: "+err.Error(), "", false)
		return
	}
	// Which image a profile means is decided in three steps: environment,
	// catalogue, compiled default (spec/16). cfg.SandboxImages knows the first
	// and the third — the catalogue is fetched where the wake happens, and the
	// doctor had no hold of it. So on an installation that runs the published
	// images it reported three missing local build products that this host has
	// never had and does not need (#118).
	//
	// The check that somebody reads BEFORE a restart must not be the one that
	// invents work. Whoever believes it builds images nobody needs; whoever
	// learns not to believe it stops reading the doctor at the moment it has
	// something real to say.
	profiles := d.cfg.SandboxImages
	katalogGefragt := false
	if d.cfg.SandboxCatalogURL != "" && pool != nil {
		quelle := sandbox.NewSource(d.cfg.SandboxCatalogURL, marketplace.NewPgCache(pool), nil)
		if katalog := quelle.Images(ctx); len(katalog) > 0 {
			profiles = sandbox.Resolve(d.cfg.SandboxImageEnv, katalog)
			katalogGefragt = true
		}
	}
	// An unreachable catalogue is not a reason to keep quiet about the images —
	// but it IS a reason to say which answer this is. The compiled defaults are
	// a guess about a host that may well start something else.
	if d.cfg.SandboxCatalogURL != "" && !katalogGefragt {
		d.problem("workplace catalogue", "not reachable — the images below are the compiled defaults",
			"that is what a wake would fall back to as well; with the catalogue reachable the answer may differ", false)
	}

	byImage := map[string]int{}
	for value, n := range wanted {
		image := strings.TrimSpace(value)
		switch {
		case image == "":
			image = d.cfg.SandboxImage
		case profiles[image] != "":
			image = profiles[image]
		}
		byImage[image] += n
	}
	if len(byImage) == 0 {
		d.ok("sandbox images", "no agents yet")
		return
	}

	names := make([]string, 0, len(byImage))
	for image := range byImage {
		names = append(names, image)
	}
	sort.Strings(names)

	if !dockerReachable(ctx) {
		d.problem("docker", "no daemon reachable",
			"running the control plane in a container? then it needs the host's socket: "+
				"-v /var/run/docker.sock:/var/run/docker.sock", true)
		return
	}
	d.ok("docker", "reachable")

	for _, image := range names {
		if imageExists(ctx, image) {
			d.ok("image "+image, fmt.Sprintf("present, %d agent(s)", byImage[image]))
			continue
		}
		// A published image is no obstacle: the host pulls it on the first wake.
		// It still stands here because `covey doctor` is read before a restart,
		// and "the first run takes longer and needs network" is a piece of
		// information you want to have then.
		if sandbox.Pullable(image) {
			d.problem("image "+image,
				fmt.Sprintf("not on this host yet, %d agent(s) work in it", byImage[image]),
				"the runner pulls it on the first wake; `docker pull "+image+"` does it now", false)
			continue
		}
		target := sandbox.BuildHint(profiles, image)
		if target == "" {
			// Somebody's own image: this repository has no command that would
			// build it, and naming one anyway would send the reader in circles.
			d.problem("image "+image,
				fmt.Sprintf("missing, %d agent(s) work in it", byImage[image]),
				"docker pull "+image, true)
			continue
		}
		// Two routes, because there are two kinds of installation. Whoever runs
		// covey as a container has no checkout and cannot run a make target —
		// for them the answer is the variable, and after an upgrade that is the
		// more common case, not the rarer one.
		remedy := "build it: " + target
		if env := sandbox.EnvVarFor(profiles, image); env != "" {
			remedy += "; without a checkout set " + env + " to an image you have and restart"
		}
		d.problem("image "+image,
			fmt.Sprintf("missing, %d agent(s) work in it", byImage[image]), remedy, true)
	}
}

// checkHomeStore names the new operational obligation rather than assuming it
// is known: the blocks need backup like the database.
func (d *doctor) checkHomeStore(ctx context.Context, pool *pgxpool.Pool) {
	if !d.cfg.HomeStore {
		d.problem("home store", "switched off (COVEY_HOME_STORE=false)",
			"homes then have no snapshots, no rollback, and are unrecoverable when lost", false)
		return
	}
	switch strings.ToLower(strings.TrimSpace(d.cfg.BlobStore)) {
	case "", "builtin":
		dir := filepath.Join(d.cfg.DataDir, "blocks")
		size, files := dirSize(dir)
		detail := "directory " + dir
		if files > 0 {
			detail += fmt.Sprintf(", %s in %d blocks", humanBytes(size), files)
		} else {
			detail += ", still empty"
		}
		// Confirmed or not — that is the difference between a hint that ends and
		// one that turns into a fixture. The platform cannot check this: it does
		// not see into someone else's backup. It can only record that somebody
		// took on the duty, and
		// when.
		var bestaetigt string
		_ = pool.QueryRow(ctx,
			`SELECT value FROM system_settings WHERE key=$1`, settings.HomeStoreBackup).Scan(&bestaetigt)
		if bestaetigt != "" {
			wann := bestaetigt
			if ts, err := time.Parse(time.RFC3339, bestaetigt); err == nil {
				wann = ts.Format("2006-01-02")
			}
			d.ok("home store", detail+" — in the backup, confirmed "+wann)
		} else {
			d.problem("home store", detail,
				"this directory needs backup like the database — of a 7 GB home, 48 MB exist nowhere else. "+
					"Confirm it under Administration → Diagnostics once it is in yours; the check is then done.", false)
		}
	case "s3":
		store, err := homestore.NewS3(d.cfg.S3Endpoint, d.cfg.S3Bucket, d.cfg.S3Prefix, homestore.Credentials{
			AccessKey: d.cfg.S3AccessKey, SecretKey: d.cfg.S3SecretKey, Region: d.cfg.S3Region,
		}, d.cfg.S3PathStyle)
		if err != nil {
			d.problem("home store", "s3 configuration incomplete: "+err.Error(),
				"COVEY_S3_ENDPOINT, COVEY_S3_BUCKET, COVEY_S3_ACCESS_KEY, COVEY_S3_SECRET_KEY", true)
			return
		}
		probeCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
		defer cancel()
		if err := store.Check(probeCtx); err != nil {
			d.problem("home store", "object store not usable: "+err.Error(),
				"homes cannot be synced until it is", true)
			return
		}
		d.ok("home store", "object store "+d.cfg.S3Endpoint+"/"+d.cfg.S3Bucket+" reachable and writable")
	default:
		d.problem("home store", "unknown backend "+d.cfg.BlobStore, "COVEY_BLOB_STORE: builtin | s3", true)
	}

	var snapshots, withHome int
	_ = pool.QueryRow(ctx,
		`SELECT count(*), count(DISTINCT agent_id) FROM home_snapshots`).Scan(&snapshots, &withHome)
	if snapshots > 0 {
		d.ok("snapshots", fmt.Sprintf("%d, over %d agent(s)", snapshots, withHome))
	}
}

// checkEgressMode says whether the allowlist is applied, and where it is not,
// why. An operator's COVEY_EGRESS_ENFORCE=false is a decision written down and
// is reported as such; a provider that cannot enforce is a finding, because
// nobody decided that sandboxes reach any host (#445).
func (d *doctor) checkEgressMode(inContainer bool) {
	switch {
	case !d.cfg.EgressEnforce:
		d.ok("egress", "NOT enforced (COVEY_EGRESS_ENFORCE=false) — sandboxes reach any host, the allowlists are kept but not applied")
	case !d.cfg.EgressEnforced():
		d.problem("egress", fmt.Sprintf("NOT enforced — the sandbox provider %q cannot enforce the allowlist, sandboxes reach any host", d.cfg.SandboxProvider),
			"COVEY_SANDBOX_PROVIDER=docker, or COVEY_EGRESS_ENFORCE=false to record that egress stays open", false)
	case d.cfg.CooperativeProxyUnreachable(inContainer):
		d.problem("egress", "enforced, but the proxy binds a free port inside this container that no host publishes — sandboxes get nothing out, not even to their LLM",
			"COVEY_EGRESS_LISTEN_ADDR=:8495 and publish 8495:8495 (docker-compose.yml does both)", true)
	case d.cfg.EgressIsolation != "network":
		// Said as plainly as it is: "enforced" alone read as a guarantee, and
		// in this mode the allowlist binds only what chooses to use the proxy.
		d.ok("egress", "enforced, but only cooperatively — a sandbox can connect around the proxy, so this does not stop "+
			"exfiltration; COVEY_EGRESS_ISOLATION=network is the mode that does")
	}
}

// checkEgress looks at the enforcement point — including the objects of
// earlier versions, which the control plane clears away at the next start.
func (d *doctor) checkEgress(ctx context.Context) {
	d.checkEgressMode(config.RunningInContainer())
	if !d.cfg.EgressEnforced() || d.cfg.EgressIsolation != "network" {
		return
	}
	if !dockerReachable(ctx) {
		return // already reported
	}
	image := cmp.Or(d.cfg.EgressProxyImage, runner.DefaultEgressProxyImage)
	if !imageExists(ctx, image) {
		d.problem("egress proxy", "image "+image+" missing, and hard isolation needs it",
			"build it: make egress-image, or name covey's own image in COVEY_EGRESS_PROXY_IMAGE", true)
	} else {
		d.ok("egress proxy", "image present, hard network isolation")
	}
	if legacyEgressPresent(ctx) {
		d.problem("egress (old)", "objects of an earlier version still there",
			"they are removed at the next `covey serve` — the segment carries the runner now", false)
	}
}

func (d *doctor) checkRunners(ctx context.Context, pool *pgxpool.Pool) {
	store := runnerstore.NewStore(pool)
	rows, err := pool.Query(ctx, `SELECT id FROM organizations`)
	if err != nil {
		return
	}
	defer rows.Close()
	var orgs []uuid.UUID
	for rows.Next() {
		var id uuid.UUID
		if err := rows.Scan(&id); err == nil {
			orgs = append(orgs, id)
		}
	}
	var withRemote int
	for _, org := range orgs {
		if remote, err := store.HasRemote(ctx, org); err == nil && remote {
			withRemote++
		}
	}
	switch {
	case len(orgs) == 0:
		return
	case withRemote == 0:
		d.ok("runners", fmt.Sprintf("%d organisation(s), all on the built-in runner", len(orgs)))
	default:
		d.ok("runners", fmt.Sprintf("%d of %d organisation(s) have a registered runner — "+
			"the built-in one runs beside it and takes over when it cannot", withRemote, len(orgs)))
	}
}

// --- the small helpers, all of them read-only ---

func dockerReachable(ctx context.Context) bool {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	return exec.CommandContext(ctx, "docker", "version", "--format", "{{.Server.Version}}").Run() == nil
}

func imageExists(ctx context.Context, image string) bool {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	return exec.CommandContext(ctx, "docker", "image", "inspect", image).Run() == nil
}

func legacyEgressPresent(ctx context.Context) bool {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	if exec.CommandContext(ctx, "docker", "network", "inspect", "covey-egress-internal").Run() == nil {
		return true
	}
	return exec.CommandContext(ctx, "docker", "inspect", "covey-egress-proxy").Run() == nil
}

func dirSize(root string) (int64, int) {
	var total int64
	var files int
	_ = filepath.WalkDir(root, func(_ string, entry os.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return nil //nolint:nilerr // a store that is not there is simply empty
		}
		if info, err := entry.Info(); err == nil {
			total += info.Size()
			files++
		}
		return nil
	})
	return total, files
}

func humanBytes(n int64) string {
	units := []string{"B", "KB", "MB", "GB", "TB"}
	v := float64(n)
	i := 0
	for v >= 1024 && i < len(units)-1 {
		v /= 1024
		i++
	}
	if i == 0 {
		return fmt.Sprintf("%d %s", n, units[i])
	}
	return fmt.Sprintf("%.1f %s", v, units[i])
}
