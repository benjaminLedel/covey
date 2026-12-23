package runner

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"

	"covey/internal/daemon/sharedir"
)

// Share is a folder of this host an agent works in (#885), mounted into its
// sandbox under ~/shared/<name>.
type Share struct {
	Name     string
	Path     string
	ReadOnly bool
}

// shareName keeps a name to what can be one path element and nothing else.
var shareName = regexp.MustCompile(`^[\pL\pN][\pL\pN ._()-]{0,79}$`)

// ValidShareName tells whether a folder can carry this name for an agent.
func ValidShareName(name string) bool { return shareName.MatchString(name) }

// shareMounts are docker's flags for the folders. `--mount` and not `-v`: a
// colon or comma in a path is somebody's folder name, not our syntax, and -v
// would create a folder that is not there — an empty one, root's, in the place
// somebody's drive is usually mounted.
func shareMounts(shares []Share) ([]string, error) {
	if len(shares) == 0 {
		return nil, nil
	}
	var args []string
	var notes []sharedir.Note
	for _, s := range shares {
		if !ValidShareName(s.Name) {
			return nil, fmt.Errorf("the shared folder %q has a name that cannot be used", s.Name)
		}
		info, err := os.Stat(s.Path)
		if err != nil || !info.IsDir() || !filepath.IsAbs(s.Path) {
			return nil, fmt.Errorf("the shared folder %q is not there right now", s.Name)
		}
		mount := csvField("type=bind") + "," + csvField("source="+s.Path) + "," +
			csvField("target="+sandboxHome+"/"+sharedir.Root+"/"+s.Name)
		if s.ReadOnly {
			mount += ",readonly"
		}
		args = append(args, "--mount", mount)
		notes = append(notes, sharedir.Note{Name: s.Name, ReadOnly: s.ReadOnly, OnComputer: true})
	}
	raw, err := json.Marshal(notes)
	if err != nil {
		return nil, err
	}
	return append(args, "-e", sharedir.Env+"="+string(raw)), nil
}

// csvField quotes one field of --mount, which docker reads as a CSV line.
func csvField(v string) string {
	quoted := false
	out := make([]rune, 0, len(v)+2)
	for _, r := range v {
		switch r {
		case '"':
			quoted = true
			out = append(out, '"')
		case ',':
			quoted = true
		}
		out = append(out, r)
	}
	if !quoted {
		return v
	}
	return `"` + string(out) + `"`
}
