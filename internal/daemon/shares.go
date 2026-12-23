package daemon

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"covey/internal/daemon/sharedir"
)

// withShares tells the agent which folders somebody shares with it (#885).
// Added by the daemon for the reason the workplace is: only it can see what is
// there for this run.
func withShares(prompt, home string) string {
	notes := readShares(home)
	if len(notes) == 0 {
		return prompt
	}
	var b strings.Builder
	b.WriteString("## Folders shared with you\n\n" +
		"People you work for share folders of their computer with you. They are theirs: do not move, rename or " +
		"delete what is in them unless that is the task.\n")
	for _, n := range notes {
		b.WriteString("\n- `~/" + sharedir.Root + "/" + n.Name + "/` — ")
		switch {
		case n.ReadOnly:
			b.WriteString("to read. What you change there does not reach the person; put results elsewhere and say where.")
		case n.OnComputer:
			b.WriteString("to read and write. This is the folder itself: every change is there at once, and there is no second copy.")
		default:
			b.WriteString("to read and write. It is kept in step with the person's computer; a file both of you changed is kept twice.")
		}
	}
	if strings.TrimSpace(prompt) == "" {
		return b.String()
	}
	return prompt + "\n\n" + b.String()
}

// readShares reads the notes. They lie in the agent's home, so nothing in them
// is taken on trust: a note counts for a folder that exists, under the note's
// own file name.
func readShares(home string) []sharedir.Note {
	if home == "" {
		return nil
	}
	var out []sharedir.Note
	mounted := map[string]bool{}
	if raw := os.Getenv(sharedir.Env); raw != "" {
		_ = json.Unmarshal([]byte(raw), &out)
		for _, n := range out {
			mounted[n.Name] = true
		}
	}
	dir := filepath.Join(home, filepath.FromSlash(sharedir.NotesDir))
	entries, err := os.ReadDir(dir)
	if err != nil {
		return out
	}
	for _, e := range entries {
		name, ok := strings.CutSuffix(e.Name(), ".json")
		if !ok || mounted[name] || !e.Type().IsRegular() || strings.ContainsAny(name, "`\n\r/\\") || len(out) == 32 {
			continue
		}
		if info, err := os.Lstat(filepath.Join(home, sharedir.Root, name)); err != nil || !info.IsDir() {
			continue
		}
		raw, err := os.ReadFile(filepath.Join(dir, e.Name()))
		var n sharedir.Note
		if err != nil || len(raw) > 4096 || json.Unmarshal(raw, &n) != nil {
			continue
		}
		n.Name, n.OnComputer = name, false
		out = append(out, n)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out
}
