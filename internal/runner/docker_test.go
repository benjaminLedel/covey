package runner

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/google/uuid"
)

func TestRewriteLoopbackForDocker(t *testing.T) {
	cases := map[string]string{
		"ws://localhost:8494/api/daemon/ws": "ws://host.docker.internal:8494/api/daemon/ws",
		"ws://127.0.0.1:8494/api/daemon/ws": "ws://host.docker.internal:8494/api/daemon/ws",
		"ws://[::1]:8494/api/daemon/ws":     "ws://host.docker.internal:8494/api/daemon/ws",
		"ws://localhost/api/daemon/ws":      "ws://host.docker.internal/api/daemon/ws",
		// Real hostnames stay untouched. That is the right call — the function
		// cannot guess here — but it is also the spot where a misconfigured
		// COVEY_PUBLIC_URL passes through unchecked: the sandbox then dials back
		// over the open network. config.DataPlaneWarnings warns about that at
		// startup for exactly this reason.
		"wss://covey.example.com/api/daemon/ws": "wss://covey.example.com/api/daemon/ws",
		"ws://10.0.0.5:8494/api/daemon/ws":      "ws://10.0.0.5:8494/api/daemon/ws",
	}
	for in, want := range cases {
		if got := rewriteLoopbackForDocker(in); got != want {
			t.Errorf("rewriteLoopbackForDocker(%q) = %q, want %q", in, got, want)
		}
	}
}

// TestDockerStart checks the command line the provider builds —
// against a fake docker binary, without real Docker.
func TestDockerStart(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the fake binary is a shell script")
	}
	dir := t.TempDir()
	argsFile := filepath.Join(dir, "args")
	fake := filepath.Join(dir, "docker")
	script := "#!/bin/sh\nprintf '%s\\n' \"$@\" >> " + argsFile + "\necho containerid\n"
	if err := os.WriteFile(fake, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}

	agentID := uuid.New()
	p := &Docker{Image: "covey-sandbox:test", DataDir: dir, DockerBin: fake}
	container, _, err := p.Start(context.Background(), StartSandbox{
		AgentID: agentID,
		Env: map[string]string{
			"COVEY_WS_URL":       "ws://localhost:8494/api/daemon/ws",
			"COVEY_DAEMON_TOKEN": "tok",
			"COVEY_AGENT_ID":     agentID.String(),
		},
	})
	if err != nil {
		t.Fatalf("Start: %v", err)
	}

	raw, err := os.ReadFile(argsFile)
	if err != nil {
		t.Fatal(err)
	}
	got := string(raw)
	for _, want := range []string{
		"covey-sandbox-" + agentID.String(),
		"COVEY_WS_URL=ws://host.docker.internal:8494/api/daemon/ws",
		"COVEY_DAEMON_TOKEN=tok",
		"HOME=" + sandboxHome,
		"host.docker.internal:host-gateway",
		"covey-sandbox:test",
		// #706: no capabilities, no setuid escalation, a process limit.
		"--cap-drop=ALL",
		"--security-opt=no-new-privileges",
		"--pids-limit=4096",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("docker invocation does not contain %q:\n%s", want, got)
		}
	}
	// No memory limit unless the operator sets one.
	if strings.Contains(got, "--memory") {
		t.Errorf("a memory limit nobody set:\n%s", got)
	}
	// The agent home has to exist on the host and be mounted.
	home := filepath.Join(dir, "homes", agentID.String())
	info, err := os.Stat(home)
	if err != nil {
		t.Errorf("agent home %s was not created: %v", home, err)
	}
	if !strings.Contains(got, home+":"+sandboxHome) {
		t.Errorf("volume mount %s:%s is missing:\n%s", home, sandboxHome, got)
	}
	// Regression: the chown to sandboxUID is best-effort (only succeeds as
	// root) and was observed to silently not take effect on Docker Desktop for
	// Mac — the bind mount kept the caller's own uid. A 0o700 directory then
	// leaves the sandbox user with no traverse permission on its own home; Go's
	// os/exec chdir()s into it when starting the runtime (cmd.Dir), and that
	// EACCES surfaces as "fork/exec <runtime>: permission denied" — reading
	// like the runtime binary itself is broken, not like a directory the agent
	// cannot enter. The mode has to grant "other" traverse (x) regardless of
	// which uid ends up owning it.
	if info != nil && info.Mode().Perm()&0o001 == 0 {
		t.Errorf("agent home %s is not traversable by \"other\" (mode %o) — "+
			"a failed chown to the sandbox uid would then lock that user out of its own home",
			home, info.Mode().Perm())
	}

	if err := p.Stop(context.Background(), container); err != nil {
		t.Errorf("Stop: %v", err)
	}
}

// TestDockerCheck: the self-check has to name the two ways a fresh
// installation fails — and stay silent when nothing is in the way. Both
// answers matter equally: a check that cries wolf gets ignored, and one that
// says nothing lets the first wake do the explaining.
func TestDockerCheck(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the fake binary is a shell script")
	}
	// fakeDocker writes a script that fails for exactly the given first
	// argument ("version", "image") and succeeds otherwise.
	fakeDocker := func(t *testing.T, failOn string) string {
		t.Helper()
		path := filepath.Join(t.TempDir(), "docker")
		script := "#!/bin/sh\nif [ \"$1\" = \"" + failOn + "\" ]; then\n" +
			"  echo 'Cannot connect to the Docker daemon' >&2\n  exit 1\nfi\necho ok\n"
		if err := os.WriteFile(path, []byte(script), 0o755); err != nil {
			t.Fatal(err)
		}
		return path
	}

	// No daemon: everything else is beside the point, so only that is said.
	p := &Docker{Image: "covey-sandbox:test", DockerBin: fakeDocker(t, "version")}
	problems, present := p.Check(context.Background(), Check{})
	if len(problems) != 1 || !strings.Contains(problems[0], "docker.sock") {
		t.Fatalf("a missing daemon has to name the socket: %v", problems)
	}
	if present != nil {
		t.Errorf("without a daemon nothing may be claimed about images: %v", present)
	}

	// Daemon there, image missing: the message has to carry the build command,
	// otherwise the reader is left looking for it. It comes from the control
	// plane, which is the side that knows the profile behind the reference.
	p = &Docker{Image: "covey-sandbox:test", DockerBin: fakeDocker(t, "image")}
	problems, _ = p.Check(context.Background(), Check{
		Hints: map[string]string{"covey-sandbox:test": "make sandbox-image"},
	})
	if len(problems) != 1 || !strings.Contains(problems[0], "make sandbox-image") {
		t.Fatalf("a missing image has to name how to build it: %v", problems)
	}

	// Without a hint the catalogue answers — for its own images. This is the
	// path a message takes that reaches the runner from an older control plane.
	p = &Docker{Image: "covey-sandbox:latest", DockerBin: fakeDocker(t, "image")}
	problems, _ = p.Check(context.Background(), Check{})
	if len(problems) != 1 || !strings.Contains(problems[0], "make sandbox-image") {
		t.Fatalf("the catalogue has to carry an unhinted profile image: %v", problems)
	}

	// An image from a registry is not a problem at all: it is not absent, it is
	// merely not here yet, and `docker run` fetches it on the first wake.
	// Reporting it would tell a fresh installation it is broken — and the only
	// advice available for it would be a build it neither needs nor, in a
	// container, can run. (That it is not there yet is said where it belongs:
	// at the choice of workplace, which reports per image.)
	p = &Docker{Image: "registry.example.com/team/sandbox:2026-08", DockerBin: fakeDocker(t, "image")}
	problems, _ = p.Check(context.Background(), Check{})
	if len(problems) != 0 {
		t.Fatalf("a published image is fetched, not built: %v", problems)
	}

	// The images to ask about come from the control plane: it knows the
	// agents, a runner knows only images. Asking about every configured profile
	// instead would warn every fresh installation about a dev image nobody
	// wants.
	p = &Docker{Image: "covey-sandbox:test", DockerBin: fakeDocker(t, "image")}
	problems, _ = p.Check(context.Background(), Check{
		Images: []string{"covey-sandbox:test", "covey-sandbox-dev:test"},
		Hints:  map[string]string{"covey-sandbox-dev:test": "make sandbox-image-dev"},
	})
	if len(problems) != 2 {
		t.Fatalf("both named images have to be reported: %v", problems)
	}
	joined := strings.Join(problems, "\n")
	if !strings.Contains(joined, "make sandbox-image-dev") || !strings.Contains(joined, "covey-sandbox-dev:test") {
		t.Errorf("the dev image needs its own hint and its own name:\n%s", joined)
	}

	// Report asks, it does not warn: a workplace that is not built here belongs
	// in the interface's list — as unavailable, not as a problem of the
	// installation.
	p = &Docker{Image: "covey-sandbox:test", DockerBin: fakeDocker(t, "image")}
	problems, present = p.Check(context.Background(), Check{Report: []string{"covey-sandbox-dev:test"}})
	if len(problems) != 1 {
		// The one problem is the runner's own default image; Report adds none.
		t.Fatalf("Report must not produce problems of its own: %v", problems)
	}
	if present["covey-sandbox-dev:test"] {
		t.Errorf("a missing image must not be reported as present: %v", present)
	}

	// Everything in place: nothing to report, and what is asked about is there.
	p = &Docker{Image: "covey-sandbox:test", DockerBin: fakeDocker(t, "nothing")}
	problems, present = p.Check(context.Background(), Check{Report: []string{"covey-sandbox:test"}})
	if len(problems) != 0 {
		t.Fatalf("a working data plane has to stay silent: %v", problems)
	}
	if !present["covey-sandbox:test"] {
		t.Errorf("a present image has to be reported as present: %v", present)
	}
}

// The internal network and the proxy container carry the runner they belong to
// in their name. That is not cosmetics: as instance-wide singletons the
// sandboxes of every organisation hung off the same segment, and `--internal`
// cuts the way out, not the way sideways. Two tenants' agents could reach each
// other directly, past every allowlist.
func TestEgressSegmentIsPerRunner(t *testing.T) {
	a, b := uuid.New(), uuid.New()
	if egressNetworkFor(a) == egressNetworkFor(b) {
		t.Error("two runners must not share an internal network")
	}
	if egressProxyNameFor(a) == egressProxyNameFor(b) {
		t.Error("two runners must not share a proxy container")
	}
	// Names have to be usable: docker allows [a-zA-Z0-9][a-zA-Z0-9_.-]*, and a
	// name that is merely long is one nobody can read in a terminal.
	for _, name := range []string{egressNetworkFor(a), egressProxyNameFor(a)} {
		if len(name) > 40 {
			t.Errorf("name too long for a terminal: %q", name)
		}
		if strings.ContainsAny(name, " /:") {
			t.Errorf("name not usable as a docker name: %q", name)
		}
	}
}

// The per-sandbox token identifies the agent to the proxy. If it ever stopped
// travelling, the proxy would answer 407 fail-closed — correct, and completely
// opaque from the agent's side.
func TestEgressProxyURLCarriesThePerSandboxToken(t *testing.T) {
	agent := uuid.New().String()
	got := egressURLWithCreds("http://covey-egress:8888", agent, "geheim")
	if !strings.Contains(got, agent+":geheim@") {
		t.Errorf("the token has to be in the proxy URL: %s", got)
	}
	// Without a token the URL stays untouched — the proxy then answers 407 by
	// itself, which is the right answer and not one to fake here.
	if got := egressURLWithCreds("http://covey-egress:8888", agent, ""); got != "http://covey-egress:8888" {
		t.Errorf("without a token the URL has to stay unchanged: %s", got)
	}
}

// In hard isolation mode the sandbox has no way out but the proxy — and the
// control plane connection runs through it too. If NO_PROXY ever covered the
// control plane there, the daemon link would bypass the allowlist; if the proxy
// variables were missing, nothing would reach the outside at all.
func TestNetworkIsolationRoutesEverythingThroughTheProxy(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the fake binary is a shell script")
	}
	dir := t.TempDir()
	argsFile := filepath.Join(dir, "args")
	fake := filepath.Join(dir, "docker")
	script := "#!/bin/sh\nprintf '%s\\n' \"$@\" >> " + argsFile + "\necho ok\n"
	if err := os.WriteFile(fake, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}

	runnerID := uuid.New()
	p := &Docker{
		RunnerID: runnerID, Image: "covey-sandbox:test", DataDir: dir, DockerBin: fake,
		EgressIsolation: "network", EgressProxyImage: "covey-egress:test",
		EgressRunnerToken: "runner-token",
		EgressProxyEnv:    map[string]string{"COVEY_CONTROL_URL": "https://covey.example"},
	}
	agentID := uuid.New()
	if _, _, err := p.Start(context.Background(), StartSandbox{
		AgentID: agentID, EgressToken: "sandbox-token",
		Env: map[string]string{"COVEY_WS_URL": "wss://covey.example/api/daemon/ws"},
	}); err != nil {
		t.Fatalf("Start: %v", err)
	}

	raw, err := os.ReadFile(argsFile)
	if err != nil {
		t.Fatal(err)
	}
	got := string(raw)
	for _, want := range []string{
		egressNetworkFor(runnerID),               // the sandbox's own segment
		egressProxyNameFor(runnerID),             // and its own proxy
		"HTTPS_PROXY=http://" + agentID.String(), // through the proxy, as this agent
		"NODE_USE_ENV_PROXY=1",                   // Node programs too (#1004)
		// Gradle, which reads none of these variables
		"-Dhttps.proxyUser=" + agentID.String() + " -Dhttps.proxyPassword=sandbox-token",
		// The subcommand, so covey's own image can be the proxy image
		"covey-egress:test\negress-proxy\n",
		"COVEY_RUNNER_TOKEN=runner-token",         // the proxy authenticates as the runner
		"COVEY_CONTROL_URL=https://covey.example", // …against the control plane
	} {
		if !strings.Contains(got, want) {
			t.Errorf("missing from the docker invocation: %q\n%s", want, got)
		}
	}
	// The control plane must NOT be in NO_PROXY here: in hard mode the daemon
	// link runs through the proxy by CONNECT, and an exception would be a way
	// past the allowlist.
	for _, line := range strings.Split(got, "\n") {
		if strings.HasPrefix(line, "NO_PROXY=") && strings.Contains(line, "host.docker.internal") {
			t.Errorf("in hard mode the control plane must not bypass the proxy: %q", line)
		}
	}
	// And the database URL is gone for good — the proxy is an enforcement
	// point, not a database client.
	if strings.Contains(got, "COVEY_DATABASE_URL") {
		t.Error("the egress proxy must not be given the database URL")
	}
}

// waitDockerBin is a docker stand-in for the death case: `wait` returns the
// exit code from a file, `logs` the container's last output — and `rm` notes
// down that cleanup happened.
func waitDockerBin(t *testing.T, dir, code, containerLog string) string {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, "code"), []byte(code+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "log"), []byte(containerLog), 0o644); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "docker")
	script := `#!/bin/sh
case "$1" in
  wait) cat ` + filepath.Join(dir, "code") + ` ;;
  logs) cat ` + filepath.Join(dir, "log") + ` ;;
  rm)   printf 'entfernt\n' >> ` + filepath.Join(dir, "removed") + ` ;;
  *)    echo ok ;;
esac
`
	if err := os.WriteFile(path, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return path
}

// TestDerTodEinerSandboxTraegtIhreLetztenWorte covers a sandbox that dies at the
// start: it used to take its output along — the container ran with --rm and
// was gone before anyone could look. The record said `exit 1` and nothing
// else — a message sending a human to the host, where the container is gone.
func TestDerTodEinerSandboxTraegtIhreLetztenWorte(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("das Docker-Double ist ein Shell-Skript")
	}
	dir := t.TempDir()
	p := &Docker{DataDir: dir, DockerBin: waitDockerBin(t, dir, "1",
		"coveyd: control plane unreachable: dial tcp: connection refused\n")}

	reason := p.Wait(context.Background(), "covey-sandbox-x")
	if !strings.Contains(reason, "exit 1") {
		t.Errorf("der Exit-Code fehlt: %q", reason)
	}
	if !strings.Contains(reason, "connection refused") {
		t.Errorf("die letzte Ausgabe des Containers fehlt: %q", reason)
	}
	// Read before removal — and removal happens, because without --rm the name
	// would stay taken for the next wake.
	if _, err := os.Stat(filepath.Join(dir, "removed")); err != nil {
		t.Error("der Container wurde nach dem Lesen nicht entfernt")
	}
}

// TestEinStillerTodBleibtStill invents no sentence for a silent container.
func TestEinStillerTodBleibtStill(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("das Docker-Double ist ein Shell-Skript")
	}
	dir := t.TempDir()
	p := &Docker{DataDir: dir, DockerBin: waitDockerBin(t, dir, "137", "")}

	reason := p.Wait(context.Background(), "covey-sandbox-x")
	if strings.Contains(reason, "last output") {
		t.Errorf("ohne Ausgabe darf keine behauptet werden: %q", reason)
	}
	// The OOM suspicion stays, it is half the diagnosis.
	if !strings.Contains(reason, "out of memory") {
		t.Errorf("exit 137 sollte den OOM-Verdacht nennen: %q", reason)
	}
}

// TestNurDasEndeDerAusgabeReist keeps a container that talked for minutes from
// flooding the record — but the END must come through, the reason stands there.
func TestNurDasEndeDerAusgabeReist(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("das Docker-Double ist ein Shell-Skript")
	}
	dir := t.TempDir()
	lang := strings.Repeat("belanglose Zeile\n", 2000) + "FATAL: hier ist der Grund\n"
	p := &Docker{DataDir: dir, DockerBin: waitDockerBin(t, dir, "1", lang)}

	reason := p.Wait(context.Background(), "covey-sandbox-x")
	if len(reason) > logTailBytes+200 {
		t.Errorf("die Meldung ist mit %d Zeichen zu lang", len(reason))
	}
	if !strings.Contains(reason, "FATAL: hier ist der Grund") {
		t.Error("gekürzt wurde am falschen Ende — der Grund steht am Schluss")
	}
}

// TestAdoptOnlyRunsForAHomeThatWasAlreadyThere pins where the handover sits
// since covey#170/#201.
//
// It used to run on the branch that materialises a snapshot, and three
// ordinary paths never reach that branch — a working copy that prevails, a
// home that arrived on the host by other means, an installation without a home
// store. Those are exactly the homes that stayed root-owned. It now runs where
// every start passes.
//
// And it does NOT run for a home this start has just created: there is nothing
// inside it to hand over, and the marker beside a directory that never needed
// one is noise.
func TestAdoptOnlyRunsForAHomeThatWasAlreadyThere(t *testing.T) {
	dir := t.TempDir()
	home := filepath.Join(dir, "home")

	if n, repariert := adopt(false, home); n != 0 || repariert {
		t.Errorf("a home that is being created has nothing to hand over: %d", n)
	}
	if _, err := os.Stat(home + ".owned"); err == nil {
		t.Error("and it must not leave a marker beside a directory nobody walked")
	}

	if err := os.MkdirAll(filepath.Join(home, "repos", "app"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, "repos", "app", "datei.txt"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	adopt(true, home)
	// What the marker says depends on who is running this: as root everything
	// is handed over ("done"), as an ordinary user nothing can be ("gave-up").
	// Either way the walk happened, and that is what this pins.
	if _, err := os.Stat(home + ".owned"); err != nil {
		t.Error("a home that was already there has to be walked at the start")
	}
}

// In cooperative mode the daemon link bypasses the proxy. With a loopback
// public URL that was already so (host.docker.internal); with a real name it
// was not, and the daemon's WebSocket client — which honours HTTPS_PROXY —
// asked the allowlist for the control plane, which no agent has (#445).
func TestCooperativeNoProxyCarriesTheControlPlane(t *testing.T) {
	for _, tc := range []struct{ ws, want string }{
		{"ws://localhost:8494/api/daemon/ws", "host.docker.internal,localhost,127.0.0.1,::1"},
		{"wss://covey.example/api/daemon/ws", "host.docker.internal,localhost,127.0.0.1,::1,covey.example"},
		{"ws://10.0.0.5:8494/api/daemon/ws", "host.docker.internal,localhost,127.0.0.1,::1,10.0.0.5"},
		{"", "host.docker.internal,localhost,127.0.0.1,::1"},
	} {
		if got := cooperativeNoProxy(tc.ws); got != tc.want {
			t.Errorf("cooperativeNoProxy(%q) = %q, expected %q", tc.ws, got, tc.want)
		}
	}
}

// TestSandboxConfinement is #706 and #814: the operator's memory and CPU limits
// reach the sandbox, the confinement flags reach the egress proxy container as
// well, and a malformed limit is caught at startup rather than by docker at
// every wake.
func TestSandboxConfinement(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the fake binary is a shell script")
	}
	dir := t.TempDir()
	argsFile := filepath.Join(dir, "args")
	fake := filepath.Join(dir, "docker")
	// One line per invocation, so the proxy's run and the sandbox's can be told apart.
	script := "#!/bin/sh\necho \"$*\" >> " + argsFile + "\necho ok\n"
	if err := os.WriteFile(fake, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	p := &Docker{
		RunnerID: uuid.New(), Image: "covey-sandbox:test", DataDir: dir, DockerBin: fake,
		Memory: "4g", CPUs: "1.5", CPUShares: "256",
		EgressIsolation: "network", EgressProxyImage: "covey-egress:test",
	}
	if _, _, err := p.Start(context.Background(), StartSandbox{
		AgentID: uuid.New(),
		Env:     map[string]string{"COVEY_WS_URL": "wss://covey.example/api/daemon/ws"},
	}); err != nil {
		t.Fatalf("Start: %v", err)
	}
	raw, err := os.ReadFile(argsFile)
	if err != nil {
		t.Fatal(err)
	}
	var sandboxRun, proxyRun string
	for _, line := range strings.Split(string(raw), "\n") {
		switch {
		case strings.HasPrefix(line, "run ") && strings.HasSuffix(line, "covey-sandbox:test"):
			sandboxRun = line
		case strings.HasPrefix(line, "run ") && strings.HasSuffix(line, "covey-egress:test egress-proxy"):
			proxyRun = line
		}
	}
	if sandboxRun == "" || proxyRun == "" {
		t.Fatalf("expected a sandbox and a proxy run:\n%s", raw)
	}
	for _, want := range []string{"--cap-drop=ALL", "--security-opt=no-new-privileges", "--pids-limit=4096",
		"--memory=4g", "--cpus=1.5", "--cpu-shares=256"} {
		if !strings.Contains(sandboxRun, want) {
			t.Errorf("sandbox run lacks %q: %s", want, sandboxRun)
		}
	}
	for _, want := range []string{"--cap-drop=ALL", "--security-opt=no-new-privileges", "--pids-limit=4096"} {
		if !strings.Contains(proxyRun, want) {
			t.Errorf("proxy run lacks %q: %s", want, proxyRun)
		}
	}
	// The limits are the sandbox's. The proxy every sandbox of the segment
	// talks to must not be the one that is throttled.
	for _, unwanted := range []string{"--memory=", "--cpus=", "--cpu-shares="} {
		if strings.Contains(proxyRun, unwanted) {
			t.Errorf("proxy run carries the sandbox limit %q: %s", unwanted, proxyRun)
		}
	}

	for _, ok := range []string{"", "4g", "512m", "1.5GiB", "2048MB", "1073741824"} {
		if err := CheckMemoryLimit(ok); err != nil {
			t.Errorf("CheckMemoryLimit(%q) = %v", ok, err)
		}
	}
	for _, bad := range []string{"4 gigs", "g4", "-1g", "four"} {
		if err := CheckMemoryLimit(bad); err == nil {
			t.Errorf("CheckMemoryLimit(%q) accepted a malformed value", bad)
		}
	}

	for _, ok := range []struct{ cpus, shares string }{
		{"", ""}, {"2", ""}, {"1.5", "256"}, {"0.5", ""}, {"8", "1024"}, {"", "2"}, {" 2 ", " 512 "},
	} {
		if err := CheckCPULimits(ok.cpus, ok.shares, 8); err != nil {
			t.Errorf("CheckCPULimits(%q, %q, 8) = %v", ok.cpus, ok.shares, err)
		}
	}
	for _, bad := range []struct{ cpus, shares string }{
		{"two", ""}, {"0", ""}, {"-1", ""}, {"9", ""}, {"2c", ""},
		{"", "1"}, {"", "lots"}, {"", "1.5"}, {"", "300000"},
	} {
		if err := CheckCPULimits(bad.cpus, bad.shares, 8); err == nil {
			t.Errorf("CheckCPULimits(%q, %q, 8) accepted a value docker would refuse", bad.cpus, bad.shares)
		}
	}
	// Without a known core count only the form is checked.
	if err := CheckCPULimits("64", "", 0); err != nil {
		t.Errorf("CheckCPULimits(\"64\", \"\", 0) = %v", err)
	}
}
