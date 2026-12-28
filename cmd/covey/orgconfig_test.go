package main

import (
	"flag"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// Exercise main's process status as well as the plan text. The instance is
// synthetic and rejects every write, even when -prune is set.
func TestConfigPlanExitCode(t *testing.T) {
	if flag.Arg(0) == "config" {
		os.Args = append([]string{"covey"}, flag.Args()...)
		main()
		return
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			t.Errorf("unexpected write: %s %s", r.Method, r.URL.Path)
			http.Error(w, "read only", http.StatusMethodNotAllowed)
			return
		}
		switch r.URL.Path {
		case "/api/v1/org/config-source":
			if r.Header.Get("Authorization") == "Bearer other-key" {
				fmt.Fprint(w, `{"managed":true,"mine":false}`)
			} else {
				fmt.Fprint(w, "{}")
			}
		case "/api/v1/org":
			fmt.Fprint(w, `{"description":"original"}`)
		case "/api/v1/service-images":
			fmt.Fprint(w, `[{"pattern":"redis:7"}]`)
		default:
			fmt.Fprint(w, "null")
		}
	}))
	defer srv.Close()
	t.Setenv("COVEY_URL", srv.URL)
	t.Setenv("COVEY_TOKEN", "test")
	const detailed = "-detailed-exitcode"
	for _, tc := range []struct {
		name, config string
		flags        []string
		code         int
		contains     string
	}{
		{"unchanged", "description: original", []string{detailed}, 0, "No changes"},
		{"default", "description: updated", nil, 0, "~ organisation"},
		{"changed", "description: updated", []string{detailed}, 2, "~ organisation"},
		{"warning", "description: original", []string{detailed}, 0, "Warnings:"},
		{"kept", "service_images: []", []string{detailed}, 0, "stays as it is"},
		{"prune", "service_images: []", []string{"-prune", detailed}, 2, "- service image redis:7"},
		{"invalid", "typo: true", []string{detailed}, 1, "typo"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if tc.name == "warning" {
				t.Setenv("COVEY_TOKEN", "other-key")
			}
			dir := t.TempDir()
			if err := os.WriteFile(filepath.Join(dir, "covey.yaml"), []byte("kind: covey.org-config\nversion: 1\n"+tc.config+"\n"), 0600); err != nil {
				t.Fatal(err)
			}
			args := append([]string{"-test.run=^TestConfigPlanExitCode$", "--", "config", "plan"}, tc.flags...)
			cmd := exec.Command(os.Args[0], append(args, dir)...)
			var stderr strings.Builder
			cmd.Stderr = &stderr
			out, err := cmd.Output()
			if cmd.ProcessState == nil {
				t.Fatal(err)
			}
			if cmd.ProcessState.ExitCode() != tc.code ||
				!strings.Contains(string(out)+stderr.String(), tc.contains) ||
				(tc.code != 1 && stderr.Len() != 0) {
				t.Fatalf("want exit %d and %q, got %v, stdout %q, stderr %q", tc.code, tc.contains, err, out, stderr.String())
			}
		})
	}
}
