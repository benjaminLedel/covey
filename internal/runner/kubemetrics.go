//go:build kubernetes

package runner

import (
	"fmt"
	"net/http"
	"sync/atomic"
	"time"
)

type kubeStats struct {
	starts, failures, syncErrors, elapsed atomic.Uint64
}

func (s *kubeStats) record(start time.Time, success bool) {
	if !success {
		s.failures.Add(1)
		return
	}
	s.elapsed.Add(uint64(time.Since(start)))
	s.starts.Add(1)
}
func (n *Node) KubeMetrics(w http.ResponseWriter, _ *http.Request) {
	k, ok := n.provider.(*Kubernetes)
	if !ok {
		http.Error(w, "not configured", 503)
		return
	}
	w.Header().Set("Content-Type", "text/plain; version=0.0.4")
	fmt.Fprintf(w, "covey_sandboxes_active %d\ncovey_start_seconds_sum %f\ncovey_start_seconds_count %d\ncovey_start_failures_total %d\ncovey_snapshot_errors_total %d\n", len(n.runningAgents()), float64(k.stats.elapsed.Load())/1e9, k.stats.starts.Load(), k.stats.failures.Load(), k.stats.syncErrors.Load())
}
