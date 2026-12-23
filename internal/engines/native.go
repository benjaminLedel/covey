package engines

import (
	_ "embed"
	"path/filepath"
	"strings"
)

// The engines of a computer that runs its agents without a container (#922).
// The workplace images carry Claude Code; such a computer has no image. The
// document is compiled in and not fetched with the catalogue: an entry there
// would be offered to every container of every runner that reads it, and this
// one is a program for another system.
//
//go:embed native-engines.json
var nativeEngines []byte

// Native is the release of an engine for one system ("darwin", "arm64").
// ok=false: this build knows none.
func Native(engine, goos, goarch string) (Release, bool) {
	cat, err := parse(nativeEngines)
	if err != nil {
		return Release{}, false
	}
	return cat.Release(engine+"-"+goos+"-"+goarch, "")
}

// HostEnv is ContainerEnv for a process on the host itself: the layer is read
// where it lies.
func HostEnv(l Layer, r Release) []string {
	name := r.BinaryEnvName(l.Engine)
	env := []string{name + "=" + filepath.Join(l.Root, filepath.FromSlash(l.RelExec))}
	for _, kv := range r.Env {
		if !strings.HasPrefix(kv, name+"=") {
			env = append(env, kv)
		}
	}
	return env
}
