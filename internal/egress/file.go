package egress

import "strings"

// FileSpec is the agent-editable part of EGRESS.md: template names and own
// hosts. Base allowlist/ENV are org-wide and informational only.
type FileSpec struct {
	Templates []string
	Hosts     []FileHost
}

// FileHost is one "- host:" line.
type FileHost struct{ Pattern, Note string }

func (e *FileSpec) hasHost(pattern string) bool {
	for _, h := range e.Hosts {
		if h.Pattern == pattern {
			return true
		}
	}
	return false
}

// ParseFile reads EGRESS.md: one "templates:" line (comma separated,
// "keine" = empty) and "- host:" lines with an optional notiz. Comments (#)
// and everything else are ignored.
func ParseFile(content string) FileSpec {
	var spec FileSpec
	for _, line := range strings.Split(content, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if rest, ok := strings.CutPrefix(line, "templates:"); ok {
			for _, name := range strings.Split(rest, ",") {
				name = strings.TrimSpace(name)
				if name == "" || strings.EqualFold(name, "keine") || name == "-" {
					continue
				}
				spec.Templates = append(spec.Templates, name)
			}
			continue
		}
		line = strings.TrimSpace(strings.TrimPrefix(line, "-"))
		if rest, ok := strings.CutPrefix(line, "host:"); ok {
			var h FileHost
			if pattern, note, found := strings.Cut(rest, "notiz:"); found {
				h.Pattern, h.Note = strings.TrimSpace(pattern), strings.TrimSpace(note)
			} else {
				h.Pattern = strings.TrimSpace(rest)
			}
			if h.Pattern != "" && !spec.hasHost(h.Pattern) {
				spec.Hosts = append(spec.Hosts, h)
			}
		}
	}
	return spec
}
