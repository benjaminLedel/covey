package runtimes

import (
	"fmt"
	"regexp"
	"sort"
	"strings"

	"covey/internal/daemon"
)

// The environment of a seat's sandboxes (#858): variables an administrator
// sets on the seat and every sandbox started for an agent on it carries.
//
// They are CONFIGURATION, and the rules below exist to keep them that. A value
// typed here is stored in the clear, shown in the interface and present in the
// container for as long as it lives — the opposite of how a credential travels
// (brokered per waking phase, short-lived, spec/04). So the names under which
// the platform or an engine expects a credential are refused rather than
// trusted to be used sensibly.

// Bounds. Generous for configuration, small enough that the column cannot be
// used as a file store.
const (
	MaxEnvVars     = 64
	MaxEnvValueLen = 4096
)

var envName = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

// envReserved are the names a seat may not set, compared in upper case.
//
//   - The proxy variables are how the sandbox is pointed at the egress proxy
//     (spec/06). In the cooperative mode they ARE the enforcement, and the
//     runner writes the seat's variables after its own — a seat that set
//     HTTPS_PROXY would have switched the allowlist off for its agents.
//   - HOME is the agent home the daemon, the engine and every materialised
//     file agree on.
var envReserved = map[string]string{
	"HTTP_PROXY":  "the sandbox's route through the egress proxy",
	"HTTPS_PROXY": "the sandbox's route through the egress proxy",
	"ALL_PROXY":   "the sandbox's route through the egress proxy",
	"NO_PROXY":    "the sandbox's route through the egress proxy",
	// Whether Node programs take that route at all (#1004).
	"NODE_USE_ENV_PROXY": "the sandbox's route through the egress proxy",
	"HOME":               "the agent home",
}

// ValidateEnv checks a seat's variables and returns the first objection, worded
// for whoever typed them.
//
// What is refused, and why each:
//
//   - COVEY_* altogether. That namespace is the platform's: the daemon's
//     connection to the control plane, the engine binaries the runner mounts,
//     the plugin configuration that travels from the control plane's own
//     environment (pluginenv.go). A seat writing into it would be a second
//     source for values that have exactly one.
//   - Every variable an engine takes its credential under. A token entered
//     here would be a long-lived secret in the sandbox, readable by everyone
//     who may read the seat — it belongs under Secrets and on the seat as a
//     credential.
//   - The reserved names above.
func ValidateEnv(env map[string]string) error {
	if len(env) > MaxEnvVars {
		return fmt.Errorf("at most %d environment variables per seat", MaxEnvVars)
	}
	credentialVars := map[string]string{}
	for _, d := range daemon.Runtimes() {
		for _, c := range d.Credentials {
			if c.EnvVar != "" {
				credentialVars[strings.ToUpper(c.EnvVar)] = d.Name
			}
		}
	}
	// Sorted, so the same input always names the same variable first.
	names := make([]string, 0, len(env))
	for k := range env {
		names = append(names, k)
	}
	sort.Strings(names)
	for _, k := range names {
		v := env[k]
		upper := strings.ToUpper(k)
		switch {
		case !envName.MatchString(k):
			return fmt.Errorf("%q is not a variable name (letters, digits and _, not starting with a digit)", k)
		case upper == "COVEY_EDUCA_BASE_URL":
			return fmt.Errorf("%s cannot be set here — enter the address of your instance under Endpoint on this seat, "+
				"together with the models it serves", k)
		case strings.HasPrefix(upper, "COVEY_"):
			return fmt.Errorf("%s: the COVEY_ namespace belongs to the platform and cannot be set on a seat", k)
		case envReserved[upper] != "":
			return fmt.Errorf("%s is set by the platform (%s) and cannot be set on a seat", k, envReserved[upper])
		case credentialVars[upper] != "":
			return fmt.Errorf("%s carries the credential of the engine %s — store the value under Secrets "+
				"and add it to the seat as a credential", k, credentialVars[upper])
		case len(v) > MaxEnvValueLen:
			return fmt.Errorf("%s: the value is longer than %d bytes", k, MaxEnvValueLen)
		case strings.ContainsAny(v, "\x00\n\r"):
			return fmt.Errorf("%s: the value must be a single line", k)
		}
	}
	return nil
}
