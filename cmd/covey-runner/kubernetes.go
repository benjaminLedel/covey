//go:build kubernetes

package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"time"

	"covey/internal/runner"
)

func init() {
	helper = runner.HomeHelper
	enableKubernetes = startKubernetes
}

func startKubernetes(ctx context.Context, node *runner.Node, cfg config, log *slog.Logger) (func(), error) {

	if cfg.Egress.Disabled || cfg.Egress.mode() != "proxy" || cfg.Egress.ListenAddr != ":8495" || len(cfg.Images) == 0 {
		return nil, fmt.Errorf("Kubernetes requires enforced proxy :8495 and an image allowlist")
	}
	if err := runner.NewKubernetesNode(ctx, node, os.Getenv("COVEY_HELPER_IMAGE")); err != nil {
		return nil, err
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /metrics", node.KubeMetrics)
	srv := &http.Server{Addr: ":9090", Handler: mux, ReadHeaderTimeout: 5 * time.Second}

	go func() {
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Error("metrics", "err", err)
		}
	}()

	return func() { _ = srv.Close() }, nil
}
