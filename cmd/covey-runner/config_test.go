package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/google/uuid"

	"covey/internal/engines"
)

// The config is what `register` leaves behind and `run` picks up. A round trip
// through both is the only thing that says the two agree — they are written
// apart, and a key that one writes and the other ignores is a setting that
// silently does nothing.
func TestConfigRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sub", "config.toml")
	want := config{
		URL: "https://covey.example", Token: "geheim",
		WorkDir:      "/var/lib/covey-runner",
		Images:       []string{"covey-sandbox:test", "covey-sandbox:dev"},
		Tags:         []string{"arm64", "gpu"},
		MaxSandboxes: 3,
	}
	if err := writeConfig(path, want); err != nil {
		t.Fatal(err)
	}
	// The token is what this host acts for its organisation with, so the file
	// must not be readable by anybody else.
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if mode := info.Mode().Perm(); mode != 0o600 {
		t.Errorf("the config is mode %v — the token is in it", mode)
	}

	got, err := readConfig(path)
	if err != nil {
		t.Fatal(err)
	}
	if got.URL != want.URL || got.Token != want.Token || got.WorkDir != want.WorkDir {
		t.Errorf("scalars did not survive: %+v", got)
	}
	if got.MaxSandboxes != want.MaxSandboxes {
		t.Errorf("max_sandboxes = %d, expected %d", got.MaxSandboxes, want.MaxSandboxes)
	}
	if strings.Join(got.Images, ",") != strings.Join(want.Images, ",") {
		t.Errorf("images = %v", got.Images)
	}
	if strings.Join(got.Tags, ",") != strings.Join(want.Tags, ",") {
		t.Errorf("tags = %v", got.Tags)
	}
}

// A hand-written config without an image claim must NOT get one through the
// default. A claim nobody made cost an organisation its data plane once: the
// registered runner claimed covey-sandbox:latest, the agents needed the deploy
// image, and nobody was a candidate.
func TestReadConfigClaimsNoImageByDefault(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.toml")
	os.WriteFile(path, []byte("url = \"https://covey.example\"\ntoken = \"t\"\n"), 0o600)
	cfg, err := readConfig(path)
	if err != nil {
		t.Fatal(err)
	}
	if len(cfg.Images) != 0 {
		t.Errorf("a config without images got %v", cfg.Images)
	}
	// The work directory does have a default — without one there is nowhere
	// to put a home.
	if cfg.WorkDir == "" {
		t.Error("work_dir has no default")
	}
}

// A typo in max_sandboxes that silently means "no limit" is the one failure
// this setting exists to prevent.
func TestReadConfigRefusesAnUnreadableLimit(t *testing.T) {
	for _, value := range []string{`"drei"`, `"-1"`, `"3.5"`} {
		path := filepath.Join(t.TempDir(), "config.toml")
		os.WriteFile(path, []byte("max_sandboxes = "+value+"\n"), 0o600)
		if _, err := readConfig(path); err == nil {
			t.Errorf("max_sandboxes = %s was accepted", value)
		}
	}
	// Zero IS a value: it means no limit, and somebody wrote it down.
	path := filepath.Join(t.TempDir(), "config.toml")
	os.WriteFile(path, []byte("max_sandboxes = \"0\"\n"), 0o600)
	cfg, err := readConfig(path)
	if err != nil || cfg.MaxSandboxes != 0 {
		t.Errorf("max_sandboxes = 0: %+v, %v", cfg, err)
	}
}

// Without a config there is nothing to run, and the message has to say what to
// do — a runner is installed by somebody who has just met it.
func TestReadConfigWithoutAFileSaysWhatToDo(t *testing.T) {
	_, err := readConfig(filepath.Join(t.TempDir(), "gibtesnicht.toml"))
	if err == nil {
		t.Fatal("a missing config was accepted")
	}
	if !strings.Contains(err.Error(), "register") {
		t.Errorf("the message does not name the way out: %v", err)
	}
}

// Comments and blank lines are what the written file is full of, and a
// hand-edited one has more. Neither may become a setting.
func TestReadConfigIgnoresCommentsAndNoise(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.toml")
	os.WriteFile(path, []byte(`# ein Kommentar

url = "https://covey.example"
eine zeile ohne gleichheitszeichen
# token = "nicht dieser"
token = "echt"
`), 0o600)
	cfg, err := readConfig(path)
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Token != "echt" {
		t.Errorf("token = %q — a commented-out line was read", cfg.Token)
	}
	if cfg.URL != "https://covey.example" {
		t.Errorf("url = %q", cfg.URL)
	}
}

func TestQuoteAndParseList(t *testing.T) {
	if got := quoteList(nil); got != "" {
		t.Errorf("quoteList(nil) = %q", got)
	}
	if got := quoteList([]string{"a", "b"}); got != `"a", "b"` {
		t.Errorf("quoteList = %q", got)
	}
	for _, tc := range []struct {
		in   string
		want string
	}{
		{`["a", "b"]`, "a,b"},
		{`[]`, ""},
		{``, ""},
		{`[ "a" ,, "b" ]`, "a,b"},
	} {
		if got := strings.Join(parseList(tc.in), ","); got != tc.want {
			t.Errorf("parseList(%q) = %q, expected %q", tc.in, got, tc.want)
		}
	}
}

func TestFirstOr(t *testing.T) {
	if got := firstOr(nil, "fallback"); got != "fallback" {
		t.Errorf("firstOr(nil) = %q", got)
	}
	if got := firstOr([]string{"erst", "dann"}, "fallback"); got != "erst" {
		t.Errorf("firstOr = %q", got)
	}
}

func TestStringListFlag(t *testing.T) {
	var l stringList
	l.Set("eins")
	l.Set("zwei")
	if got := l.String(); got != "eins,zwei" {
		t.Errorf("stringList = %q", got)
	}
}

// register and whoami are the two calls before the protocol takes over. Both
// have to fail with a sentence somebody can act on — a runner is set up by a
// person at a terminal, and "connection refused" is not an instruction.
func TestRegisterAndWhoami(t *testing.T) {
	ctx := context.Background()
	runnerID, orgID := uuid.New(), uuid.New()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/runner/v1/register":
			var in registerRequest
			json.NewDecoder(r.Body).Decode(&in)
			if in.Token != "gut" {
				w.WriteHeader(http.StatusForbidden)
				json.NewEncoder(w).Encode(map[string]string{"error": "this registration token is used up"})
				return
			}
			if in.Version == "" || in.Arch == "" {
				t.Error("the runner did not say what it is")
			}
			json.NewEncoder(w).Encode(map[string]any{
				"runner_id": runnerID, "org_id": orgID, "token": "eigenes-token",
			})
		case "/api/runner/v1/whoami":
			if r.Header.Get("Authorization") != "Bearer eigenes-token" {
				w.WriteHeader(http.StatusUnauthorized)
				return
			}
			json.NewEncoder(w).Encode(map[string]any{"runner_id": runnerID, "org_id": orgID})
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer srv.Close()

	// A trailing slash on the address must not produce a double one in the path.
	id, token, err := register(ctx, srv.URL+"/", "gut", "mein Rechner", []string{"arm64"})
	if err != nil {
		t.Fatalf("register: %v", err)
	}
	if token != "eigenes-token" || id.RunnerID != runnerID || id.OrgID != orgID {
		t.Errorf("register gave %+v / %q", id, token)
	}

	// A refusal carries the control plane's own sentence, not just a status.
	if _, _, err := register(ctx, srv.URL, "verbraucht", "", nil); err == nil ||
		!strings.Contains(err.Error(), "used up") {
		t.Errorf("the refusal does not carry its reason: %v", err)
	}

	who, err := whoami(ctx, srv.URL, "eigenes-token")
	if err != nil {
		t.Fatalf("whoami: %v", err)
	}
	if who.RunnerID != runnerID {
		t.Errorf("whoami answered for %s", who.RunnerID)
	}
	// A wrong token says so here rather than as a WebSocket closing without a
	// reason.
	_, err = whoami(ctx, srv.URL, "falsch")
	if err == nil || !strings.Contains(err.Error(), "another instance") {
		t.Errorf("the message does not explain the 401: %v", err)
	}

	// An address nothing answers on names the address.
	if _, err := whoami(ctx, "http://127.0.0.1:1", "t"); err == nil ||
		!strings.Contains(err.Error(), "not reachable") {
		t.Errorf("an unreachable control plane: %v", err)
	}
}

func TestMessageKeepsThePartThatSaysSomething(t *testing.T) {
	if got := message(strings.NewReader(`{"error":"so nicht"}`)); got != "so nicht" {
		t.Errorf("message = %q", got)
	}
	if got := message(strings.NewReader("nur text")); got != "nur text" {
		t.Errorf("message = %q", got)
	}
}

// register is the one command somebody types on a new host. What it has to get
// right is the order: register, write the configuration, and only then check
// the connection — a token that was minted and not written down is a
// registration that has to be done again.
func TestRunRegisterWritesTheConfigBeforeCheckingTheConnection(t *testing.T) {
	ctx := context.Background()
	runnerID, orgID := uuid.New(), uuid.New()

	// A control plane that registers but does not speak the runner protocol:
	// exactly the case the check exists for — a reverse proxy that will not
	// upgrade, a firewall that lets 443 through but not the WebSocket.
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/runner/v1/register" {
			json.NewEncoder(w).Encode(map[string]any{
				"runner_id": runnerID, "org_id": orgID, "token": "eigenes-token",
			})
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	defer srv.Close()

	path := filepath.Join(t.TempDir(), "config.toml")
	err := runRegister(ctx, []string{
		"--url", srv.URL, "--token", "gut", "--config", path,
		"--work-dir", t.TempDir(), "--no-service",
		"--tag", "arm64", "--image", "covey-sandbox:test", "--max-sandboxes", "2",
	}, quietLogger())
	if err == nil {
		t.Fatal("the connection check passed against a control plane that does not speak the protocol")
	}

	// And the configuration is there anyway: the registration stands, so the
	// token must not be lost with the failed check.
	cfg, readErr := readConfig(path)
	if readErr != nil {
		t.Fatalf("the configuration was not written: %v", readErr)
	}
	if cfg.Token != "eigenes-token" {
		t.Errorf("the runner's own token is not in the file: %q", cfg.Token)
	}
	if cfg.URL != srv.URL {
		t.Errorf("url = %q", cfg.URL)
	}
	if cfg.MaxSandboxes != 2 || len(cfg.Tags) != 1 || len(cfg.Images) != 1 {
		t.Errorf("the flags did not reach the file: %+v", cfg)
	}
}

func TestRunRegisterNeedsUrlAndToken(t *testing.T) {
	ctx := context.Background()
	for _, args := range [][]string{
		{"--token", "t"},
		{"--url", "https://covey.example"},
		{},
	} {
		if err := runRegister(ctx, args, quietLogger()); err == nil {
			t.Errorf("%v was accepted", args)
		}
	}
}

// A negative sandbox limit is not a limit. It is refused BEFORE the token is
// minted — otherwise a typo costs a registration.
func TestRunRegisterRefusesANegativeLimit(t *testing.T) {
	ctx := context.Background()
	path := filepath.Join(t.TempDir(), "config.toml")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(map[string]any{
			"runner_id": uuid.New(), "org_id": uuid.New(), "token": "t",
		})
	}))
	defer srv.Close()

	err := runRegister(ctx, []string{
		"--url", srv.URL, "--token", "gut", "--config", path, "--max-sandboxes", "-1",
	}, quietLogger())
	if err == nil {
		t.Fatal("a negative sandbox limit was accepted")
	}
	if _, statErr := os.Stat(path); statErr == nil {
		t.Error("a configuration was written despite the refusal")
	}
}

// run without a configuration says what to do; a runner is installed by
// somebody who has just met it.
func TestRunRunWithoutAConfig(t *testing.T) {
	err := runRun(context.Background(),
		[]string{"--config", filepath.Join(t.TempDir(), "gibtesnicht.toml")}, quietLogger())
	if err == nil {
		t.Fatal("run started without a configuration")
	}
	if !strings.Contains(err.Error(), "register") {
		t.Errorf("the message does not name the way out: %v", err)
	}
}

// The unit is printed rather than installed when asked — a runner on a machine
// with a different init system is a person who needs the text, not an error.
func TestInstallServicePrintsTheUnit(t *testing.T) {
	out := captureRunnerStdout(t, func() {
		if err := runInstallService(context.Background(),
			[]string{"--print", "--config", "/etc/covey-runner/config.toml"}, quietLogger()); err != nil {
			t.Fatal(err)
		}
	})
	for _, want := range []string{"[Unit]", "ExecStart=", "--config /etc/covey-runner/config.toml", "[Install]"} {
		if !strings.Contains(out, want) {
			t.Errorf("the printed unit is missing %q:\n%s", want, out)
		}
	}
}

// systemd announces itself by a directory nothing else creates. On anything
// that is not Linux the answer is no, without looking.
func TestSystemdPresent(t *testing.T) {
	got := systemdPresent()
	if runtime.GOOS != "linux" && got {
		t.Errorf("systemdPresent() = true on %s", runtime.GOOS)
	}
}

func TestRunnerUsageNamesEverySubcommand(t *testing.T) {
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	old := os.Stderr
	os.Stderr = w
	usage()
	w.Close()
	os.Stderr = old
	buf := make([]byte, 8192)
	n, _ := r.Read(buf)
	out := string(buf[:n])
	for _, cmd := range []string{"register", "run", "install-service", "remove-service", "version"} {
		if !strings.Contains(out, cmd) {
			t.Errorf("the usage does not name %q:\n%s", cmd, out)
		}
	}
}

func quietLogger() *slog.Logger {
	return slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelError}))
}

func captureRunnerStdout(t *testing.T, f func()) string {
	t.Helper()
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	old := os.Stdout
	os.Stdout = w
	done := make(chan string, 1)
	go func() {
		var b bytes.Buffer
		io.Copy(&b, r)
		done <- b.String()
	}()
	f()
	w.Close()
	os.Stdout = old
	return <-done
}

// On a host without systemd the installer does not refuse — the person in
// front of it needs the text, not an error. That is the path every non-Linux
// machine and every Linux with a different init system takes.
func TestInstallServiceOnAHostWithoutSystemd(t *testing.T) {
	if systemdPresent() {
		t.Skip("this host runs systemd; the fallback cannot be reached here")
	}
	err := runInstallService(context.Background(), []string{"--config", "/etc/covey-runner/config.toml"}, quietLogger())
	if err != nil {
		t.Fatalf("the installer refused instead of printing the unit: %v", err)
	}
}

// Removing a service that was never installed is not an error either: an
// operator tidying up should not have to find out first whether there is
// anything to tidy.
func TestRemoveServiceWithNothingInstalled(t *testing.T) {
	if _, err := os.Stat("/etc/systemd/system/covey-runner.service"); err == nil {
		t.Skip("a unit is installed on this host")
	}
	out := captureRunnerStdout(t, func() {
		if err := runRemoveService(context.Background(), nil, quietLogger()); err != nil {
			t.Fatalf("removing nothing was an error: %v", err)
		}
	})
	if !strings.Contains(out, "nothing to remove") {
		t.Errorf("the answer does not say there was nothing there:\n%s", out)
	}
}

// After a registration the next step stays visible even where the service
// cannot be installed — that is the whole point of the branch.
func TestInstallServiceAfterRegisterNamesTheNextStep(t *testing.T) {
	out := captureRunnerStdout(t, func() {
		installServiceAfterRegister(context.Background(), "/tmp/covey-runner.toml", quietLogger())
	})
	if !strings.Contains(out, "covey-runner run --config /tmp/covey-runner.toml") {
		t.Errorf("the next step is not named:\n%s", out)
	}
}

// A service user that does not exist is named as such. The alternative — a
// chown that fails with a numeric error — would send the reader to the file
// permissions instead of to the user they typed.
func TestHandToUserNamesAnUnknownUser(t *testing.T) {
	err := handToUser("ein-benutzer-den-es-nicht-gibt", filepath.Join(t.TempDir(), "config.toml"))
	if err == nil {
		t.Fatal("an unknown service user was accepted")
	}
	if !strings.Contains(err.Error(), "ein-benutzer-den-es-nicht-gibt") {
		t.Errorf("the error does not name the user: %v", err)
	}
}

// systemctl passes systemd's own complaint on unchanged — the message systemd
// writes is more useful than any wrapping of it.
func TestSystemctlCarriesTheComplaintOn(t *testing.T) {
	err := systemctl(context.Background(), "gibtesnicht-als-unterbefehl")
	if err == nil {
		t.Skip("systemctl accepted an invented subcommand on this host")
	}
	if !strings.Contains(err.Error(), "gibtesnicht-als-unterbefehl") {
		t.Errorf("the error does not name what was run: %v", err)
	}
}

// `run` checks who it is before it opens the link, so a wrong token says so
// here rather than as a WebSocket that closes without a reason. Against a
// control plane that refuses the token it therefore ends with that refusal and
// never gets as far as starting a node.
func TestRunRunStopsAtAnInvalidToken(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/runner/v1/whoami" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	defer srv.Close()

	dir := t.TempDir()
	path := filepath.Join(dir, "config.toml")
	if err := writeConfig(path, config{URL: srv.URL, Token: "abgelaufen", WorkDir: dir}); err != nil {
		t.Fatal(err)
	}

	err := runRun(context.Background(), []string{"--config", path}, quietLogger())
	if err == nil {
		t.Fatal("run started with a token the control plane refuses")
	}
	if !strings.Contains(err.Error(), "another instance") {
		t.Errorf("the message does not explain the refusal: %v", err)
	}
}

// verifyConnection is what register runs after writing the configuration: it
// opens the runner link once and lets it go. Against a control plane that
// answers HTTP but will not upgrade, it fails — which is the case it exists
// for, and the two seconds it costs are the point.
func TestVerifyConnectionAgainstAPlaneThatWillNotUpgrade(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	defer srv.Close()

	if err := verifyConnection(context.Background(), config{URL: srv.URL, Token: "t"}); err == nil {
		t.Error("the check passed against a control plane that does not speak the protocol")
	}
}

// What a host installs stays the host operator's decision. Where the host says
// nothing, though, the project's published document stands — the same address the
// control plane reads, so one published file reaches both sides of the seam
// instead of leaving one of them behind (spec/26).
func TestEngineCatalogueFallsBackToThePublishedDocument(t *testing.T) {
	t.Setenv("COVEY_ENGINE_CATALOG_URL", "")
	if got := engineCatalogURL(); got != engines.DefaultCatalogURL() {
		t.Fatalf("without the variable: %q, expected the published %q",
			got, engines.DefaultCatalogURL())
	}
	t.Setenv("COVEY_ENGINE_CATALOG_URL", " https://mine.example/catalog.json ")
	if got := engineCatalogURL(); got != "https://mine.example/catalog.json" {
		t.Fatalf("the set variable did not win: %q", got)
	}
}

func TestProviderValidationBeforeConfig(t *testing.T) {
	for _, provider := range []string{"misspelt", "kubernetes"} {
		if provider == "kubernetes" && enableKubernetes != nil {
			continue
		}
		t.Setenv("COVEY_RUNNER_PROVIDER", provider)
		err := runRun(t.Context(), []string{"--config", t.TempDir() + "/missing"}, quietLogger())
		if err == nil || !strings.Contains(err.Error(), provider) {
			t.Fatalf("provider %q: %v", provider, err)
		}
	}
}
