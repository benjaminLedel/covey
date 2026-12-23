package agents

import (
	"fmt"
	"slices"
	"strings"
	"unicode/utf16"
)

// Look is what an agent's bird looks like (#888). Each part that is empty comes
// from the slug, which is how every bird came about before one could choose.
//
// In names and not in numbers: it stands in the bundle, and a bundle in git is
// read by people.
type Look struct {
	Plumage string `json:"plumage,omitempty"`
	Build   string `json:"build,omitempty"`
	Facing  string `json:"facing,omitempty"`
}

// The order is the contract: the web (components/Gesicht.tsx) and the app
// (lib/face.dart) draw the entry at the same place.
var (
	Plumages = []string{"yellow", "blue", "green", "violet", "coral", "rose", "teal", "orange"}
	Builds   = []string{"round", "egg", "broad", "tall"}
	Facings  = []string{"right", "left"}
)

// Check refuses a name that nobody draws. Ignoring it would import an agent
// that looks different from what its bundle says.
func (l Look) Check() error {
	for _, part := range []struct {
		field, value string
		known        []string
	}{{"plumage", l.Plumage, Plumages}, {"build", l.Build, Builds}, {"facing", l.Facing, Facings}} {
		if part.value != "" && !slices.Contains(part.known, part.value) {
			return fmt.Errorf("look.%s must be one of %s", part.field, strings.Join(part.known, ", "))
		}
	}
	return nil
}

// Resolved fills what was not chosen with what the slug yields, so that the
// bird stays the same under another slug.
func (l Look) Resolved(slug string) Look {
	h := lookHash(slug)
	if l.Plumage == "" {
		l.Plumage = Plumages[h%8]
	}
	if l.Build == "" {
		l.Build = Builds[h/8%4]
	}
	if l.Facing == "" {
		l.Facing = Facings[h/32%2]
	}
	return l
}

// lookHash is the clients' hash: FNV-1a over UTF-16 code units, as a signed
// 32-bit number without its sign.
func lookHash(s string) int64 {
	h := uint32(2166136261)
	for _, c := range utf16.Encode([]rune(s)) {
		h = (h ^ uint32(c)) * 16777619
	}
	n := int64(int32(h))
	if n < 0 {
		n = -n
	}
	return n
}
