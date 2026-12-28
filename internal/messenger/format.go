package messenger

import (
	"html"
	"net/url"
	"regexp"
	"strings"
)

// Agents write markdown; Telegram takes a handful of HTML tags. What has no
// counterpart stays as it was written.

var (
	codeRe  = regexp.MustCompile("`([^`\n]+)`")
	linkRe  = regexp.MustCompile(`\[([^\]\n]+)\]\(([^)\s]+)\)`)
	boldRe  = regexp.MustCompile(`\*\*([^*\n]+)\*\*`)
	headRe  = regexp.MustCompile(`^#{1,6}\s+(.+?)\s*#*$`)
	listRe  = regexp.MustCompile(`^(\s*)[-*+]\s+`)
	fenceRe = regexp.MustCompile("^\\s*```")
)

func (m Out) html() string {
	var b strings.Builder
	if m.Head != "" {
		b.WriteString("<b>" + html.EscapeString(m.Head) + "</b>\n")
	}
	b.WriteString(toHTML(m.Text))
	if m.Foot != "" {
		b.WriteString("\n\n<i>" + html.EscapeString(m.Foot) + "</i>")
	}
	return b.String()
}

func (m Out) plain() string {
	out := m.Text
	if m.Head != "" {
		out = m.Head + "\n" + out
	}
	if m.Foot != "" {
		out += "\n\n" + m.Foot
	}
	return out
}

func toHTML(text string) string {
	var out, code []string
	fenced := false
	for _, line := range strings.Split(text, "\n") {
		if fenceRe.MatchString(line) {
			if fenced {
				out, code = append(out, "<pre>"+html.EscapeString(strings.Join(code, "\n"))+"</pre>"), nil
			}
			fenced = !fenced
			continue
		}
		if fenced {
			code = append(code, line)
			continue
		}
		if h := headRe.FindStringSubmatch(line); h != nil {
			out = append(out, "<b>"+html.EscapeString(strings.ReplaceAll(h[1], "**", ""))+"</b>")
			continue
		}
		out = append(out, inline(listRe.ReplaceAllString(line, "$1• ")))
	}
	if fenced {
		out = append(out, "<pre>"+html.EscapeString(strings.Join(code, "\n"))+"</pre>")
	}
	return strings.Join(out, "\n")
}

// inline handles one line. Code goes first and is not looked into again.
func inline(line string) string {
	var b strings.Builder
	for {
		at := codeRe.FindStringSubmatchIndex(line)
		if at == nil {
			return b.String() + marks(line)
		}
		b.WriteString(marks(line[:at[0]]) + "<code>" + html.EscapeString(line[at[2]:at[3]]) + "</code>")
		line = line[at[1]:]
	}
}

func marks(s string) string {
	var b strings.Builder
	for {
		at := linkRe.FindStringSubmatchIndex(s)
		if at == nil {
			return b.String() + bold(s)
		}
		b.WriteString(bold(s[:at[0]]))
		label, to := s[at[2]:at[3]], s[at[4]:at[5]]
		if u, err := url.Parse(to); err == nil && (u.Scheme == "https" || u.Scheme == "http") {
			b.WriteString(`<a href="` + html.EscapeString(to) + `">` + html.EscapeString(label) + "</a>")
		} else {
			b.WriteString(html.EscapeString(s[at[0]:at[1]]))
		}
		s = s[at[1]:]
	}
}

func bold(s string) string {
	return boldRe.ReplaceAllString(html.EscapeString(s), "<b>$1</b>")
}

// split cuts a text into parts of at most n characters, at a paragraph, a line
// or a word where there is one in the second half.
func split(text string, n int) []string {
	var out []string
	r := []rune(strings.TrimSpace(text))
	for len(r) > n {
		cut := n
		for _, sep := range []string{"\n\n", "\n", " "} {
			if i := strings.LastIndex(string(r[:n]), sep); i > 0 {
				if at := len([]rune(string(r[:n])[:i])); at > n/2 {
					cut = at
					break
				}
			}
		}
		out = append(out, strings.TrimSpace(string(r[:cut])))
		r = []rune(strings.TrimSpace(string(r[cut:])))
	}
	return append(out, string(r))
}

func clip(s string, n int) string {
	if r := []rune(s); len(r) > n {
		return string(r[:n-1]) + "…"
	}
	return s
}
