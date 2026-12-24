package runner

import (
	"context"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
)

// A runner brings itself up to date when it has nothing to do (#942).
//
// Replacing the binary is update.go's business and stays as careful as it was:
// the host refuses while it carries something and asks itself again after the
// download. What is decided here is only whether there is something to do, and
// the rule is narrow — from one published release to a newer one. A build
// somebody made by hand is there for a reason, and nothing goes backwards
// without a person saying so.

// autoRetry is how long the first failed attempt stands before the next; it
// doubles up to autoRetryMax. A host that cannot write its own file will not be
// able to in five minutes either, and every attempt downloads the archive.
const (
	autoRetry    = time.Hour
	autoRetryMax = 24 * time.Hour
)

// autoAttempt remembers what became of the automatic update of one host. It
// lies in the pool and not on the connection: a host that restarts and comes
// back with the old version would otherwise begin again at once, for ever.
type autoAttempt struct {
	to    string
	at    time.Time
	tries int
	err   string
}

func (a autoAttempt) wait() time.Duration {
	d := autoRetry
	for i := 1; i < a.tries && d < autoRetryMax; i++ {
		d *= 2
	}
	return min(d, autoRetryMax)
}

// runAutoUpdate is asked in the same gap as a planned update, once it is clear
// that nothing is planned. version is what the host reported about itself.
func (c *conn) runAutoUpdate(ctx context.Context, version string) {
	p := c.pool
	if p.AutoUpdate == nil || p.AutoTarget == nil || !hasAll(c.features, []string{FeatureSelfUpdate}) {
		return
	}
	tag, dirty := versionTag(version)
	if dirty || !IsReleaseTag(tag) {
		return
	}
	if on, err := p.AutoUpdate(ctx, c.runnerID); err != nil || !on {
		p.forgetAuto(c.runnerID)
		return
	}
	want := p.AutoTarget(ctx)
	if !newerRelease(want, tag) {
		p.forgetAuto(c.runnerID)
		return
	}
	last := p.autoAttemptOf(c.runnerID)
	if last.to == want && time.Since(last.at) < last.wait() {
		return
	}

	p.Log.Info("runner updates itself", "runner", short(c.runnerID), "from", tag, "to", want)
	res, err := p.Update(ctx, c.orgID, c.runnerID, want, p.RunnerDownloadBase)
	if err == nil && res.Busy {
		// Work came in between. Not an attempt: the next gap is as good.
		return
	}
	next := autoAttempt{to: want, at: time.Now(), tries: 1}
	if last.to == want {
		next.tries = last.tries + 1
	}
	switch {
	case err != nil:
		next.err = err.Error()
	case res.Err != "":
		next.err = res.Err
	}
	if next.err != "" {
		p.Log.Warn("automatic update failed", "runner", short(c.runnerID), "to", want, "err", next.err)
	}
	p.mu.Lock()
	p.auto[c.runnerID] = next
	p.mu.Unlock()
}

func (p *Pool) autoAttemptOf(id uuid.UUID) autoAttempt {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.auto[id]
}

func (p *Pool) forgetAuto(id uuid.UUID) {
	p.mu.Lock()
	defer p.mu.Unlock()
	delete(p.auto, id)
}

// AutoTarget answers which release the runners of this server belong on.
//
// own is the server's version if it is a release, and then that is the answer:
// runner and server fit together. A server that is none — built from main —
// takes the newest published one, asked for rarely. With a download address of
// the operator's own (base) nobody can say what lies there, and the hosts stay
// where they are until somebody presses the button.
func AutoTarget(own, base string) func(context.Context) string {
	return autoTarget(own, base, latestRelease)
}

const (
	latestFresh  = 6 * time.Hour
	latestFailed = 30 * time.Minute
)

func autoTarget(own, base string, latest func(context.Context) (string, error)) func(context.Context) string {
	if own != "" || strings.TrimSpace(base) != "" {
		return func(context.Context) string { return own }
	}
	var (
		mu    sync.Mutex
		known string
		next  time.Time
	)
	return func(ctx context.Context) string {
		mu.Lock()
		defer mu.Unlock()
		if time.Now().Before(next) {
			return known
		}
		ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
		defer cancel()
		v, err := latest(ctx)
		if err != nil {
			next = time.Now().Add(latestFailed)
			return known
		}
		known, next = v, time.Now().Add(latestFresh)
		return known
	}
}

// newerRelease says whether release a comes after release b. A pre-release
// comes before the release of the same number; two pre-releases of one number
// are not put in an order here, that step is a person's.
func newerRelease(a, b string) bool {
	if !IsReleaseTag(a) || !IsReleaseTag(b) {
		return false
	}
	numA, preA, _ := strings.Cut(strings.TrimPrefix(a, "v"), "-")
	numB, preB, _ := strings.Cut(strings.TrimPrefix(b, "v"), "-")
	partsA, partsB := strings.Split(numA, "."), strings.Split(numB, ".")
	for i := range partsA {
		x, errX := strconv.Atoi(partsA[i])
		y, errY := strconv.Atoi(partsB[i])
		if errX != nil || errY != nil {
			return false
		}
		if x != y {
			return x > y
		}
	}
	return preA == "" && preB != ""
}
