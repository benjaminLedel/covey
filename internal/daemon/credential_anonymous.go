package daemon

import (
	"fmt"
	"strings"
)

// CheckProbeIdentity turns a connection test that came back as nobody into a
// failed one. Some systems answer a request whose credential they did not
// understand instead of refusing it — Atlassian Cloud, handed a bare API token
// as a bearer, serves the anonymous user. The plugin then reports the identity
// it was given, the test was green, and the agent found out at its first write.
// A test whose whole point is "who are you" has failed when the answer is
// "nobody", whatever the status code said.
func CheckProbeIdentity(identity string) error {
	if !AnonymousIdentity(identity) {
		return nil
	}
	return fmt.Errorf("the system answered, but as an anonymous user (%q): the credential was not accepted — check its format in the setup instructions", identity)
}

// AnonymousIdentity reports whether a probe's identity names nobody. Plugins
// format the identity freely ("Name (mail) · Cloud"), so only the part before
// the first qualifier is compared.
func AnonymousIdentity(identity string) bool {
	s := strings.ToLower(strings.TrimSpace(identity))
	for _, sep := range []string{" · ", " (", ","} {
		if i := strings.Index(s, sep); i >= 0 {
			s = s[:i]
		}
	}
	s = strings.TrimSpace(s)
	return s == "anonymous" || s == "anonymous user"
}
