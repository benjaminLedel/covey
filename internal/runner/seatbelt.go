package runner

import (
	"fmt"
	"path/filepath"
	"strings"
)

// seatbeltPaths is what one agent gets of the computer it works on (#922).
// Every path is absolute and free of links: the system compares the real one.
type seatbeltPaths struct {
	Home string // read and write
	Temp string // read and write
	// Programs are read and run: the daemon, the engine.
	Programs []string
	// Browser is the program of the browser, where the agent has one.
	Browser string
	Shares  []Share
}

// seatbeltProfile writes the profile macOS holds the agent to, and everything
// it starts: nothing is allowed but what stands here. A person's files are not
// among it, nor their keychain, their clipboard, other programs, or a socket
// like Docker's. Over the network it reaches this computer alone, and there
// covey's egress proxy; the proxy decides what lies beyond.
func seatbeltProfile(p seatbeltPaths) (string, error) {
	var b strings.Builder
	b.WriteString(seatbeltBase)
	rule := func(what string, paths ...string) error {
		for _, path := range paths {
			if !filepath.IsAbs(path) || path == "/" || strings.ContainsAny(path, "\x00\n\r") {
				return fmt.Errorf("the path %q cannot be used", path)
			}
			q := `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(path) + `"`
			fmt.Fprintf(&b, "(allow %s (subpath %s))\n(allow file-read-metadata (path-ancestors %s))\n", what, q, q)
		}
		return nil
	}
	if err := rule("file-read* file-write*", p.Home, p.Temp); err != nil {
		return "", err
	}
	if err := rule("file-read*", p.Programs...); err != nil {
		return "", err
	}
	if p.Browser != "" {
		if err := rule("file-read*", p.Browser); err != nil {
			return "", err
		}
		b.WriteString(seatbeltBrowser)
	}
	for _, s := range p.Shares {
		what := "file-read* file-write*"
		if s.ReadOnly {
			what = "file-read*"
		}
		if err := rule(what, s.Path); err != nil {
			return "", err
		}
	}
	return b.String(), nil
}

// seatbeltBrowser: the processes of a Chrome find each other under a name of
// their own, and nothing else is added for it.
const seatbeltBrowser = `(allow mach-register mach-lookup (global-name-prefix "org.chromium.Chromium.MachPortRendezvousServer."))
`

// seatbeltBase: the system itself, readable, and what a shell, git, Python and
// the engine need of it to run at all. The arguments and environment of other
// processes are kept out by name, since they are the person's programs' own,
// and the daemon's holds its key.
const seatbeltBase = `(version 1)
(deny default)
(allow process-exec process-fork)
(allow signal (target same-sandbox))
(allow process-info* (target same-sandbox))
(allow sysctl-read)
(deny sysctl-read (sysctl-name-prefix "kern.procargs"))
(allow pseudo-tty)
(allow ipc-posix-sem ipc-posix-shm)
(allow iokit-open (iokit-registry-entry-class "RootDomainUserClient"))
(allow mach-lookup
  (global-name "com.apple.system.opendirectoryd.libinfo")
  (global-name "com.apple.system.opendirectoryd.membership")
  (global-name "com.apple.system.notification_center")
  (global-name "com.apple.system.logger")
  (global-name "com.apple.logd")
  (global-name "com.apple.trustd")
  (global-name "com.apple.trustd.agent")
  (global-name "com.apple.SystemConfiguration.configd")
  (global-name "com.apple.SystemConfiguration.DNSConfiguration"))
(allow file-read*
  (literal "/") (literal "/etc") (literal "/tmp") (literal "/var")
  (subpath "/usr") (subpath "/bin") (subpath "/sbin") (subpath "/System") (subpath "/opt") (subpath "/dev")
  (subpath "/Library/Developer") (subpath "/Library/Frameworks") (subpath "/Library/Apple")
  (subpath "/Applications/Xcode.app") (literal "/Library/Preferences/com.apple.dt.Xcode.plist")
  (subpath "/private/etc") (subpath "/private/var/select")
  (subpath "/private/var/db/dyld") (subpath "/private/var/db/timezone"))
(allow file-read-metadata
  (path-ancestors "/Library/Developer") (path-ancestors "/Library/Preferences/x")
  (path-ancestors "/Applications/Xcode.app") (path-ancestors "/private/var/select")
  (subpath "/private/var/folders"))
(allow file-read* file-write* (regex #"^/private/var/folders/[^/]+/[^/]+/T/xcrun_db"))
(allow file-write* (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty") (literal "/dev/ptmx")
  (literal "/dev/dtracehelper") (regex #"^/dev/(ttys|fd/)"))
(allow file-ioctl (regex #"^/dev/"))
(allow network-bind network-inbound (local ip "localhost:*"))
(allow network-outbound (remote ip "localhost:*"))
`
