package daemon

import (
	"fmt"
	"io"
	"os"
	"strings"
)

/* What an engine says before it gives up goes to its error output, and the
   sandbox that has it is gone soon after. A run that ends without a result
   carries the end of it in its error (#994). */

// engineErrLen is how much of it that is.
const engineErrLen = 1 << 10

// endWriter keeps the last n bytes written to it: the reason stands at the
// end, after whatever warnings came first.
type endWriter struct {
	buf []byte
	n   int
}

func (w *endWriter) Write(p []byte) (int, error) {
	w.buf = append(w.buf, p...)
	if over := len(w.buf) - w.n; over > 0 {
		w.buf = append(w.buf[:0], w.buf[over:]...)
	}
	return len(p), nil
}

// engineStderr is where an engine's error output goes: to that of the daemon,
// as before, and into end.
func engineStderr() (out io.Writer, end *endWriter) {
	end = &endWriter{n: engineErrLen}
	return io.MultiWriter(os.Stderr, end), end
}

// engineExit words the end of a run without a result. env is what the run was
// started with; the credentials in it are masked.
func engineExit(engine string, err error, end *endWriter, env []string) string {
	msg := fmt.Sprintf("%s exit: %v", engine, err)
	said := strings.ToValidUTF8(string(end.buf), "")
	if len(end.buf) == end.n {
		// It begins in the middle of a line, which may be the middle of a
		// credential that would not be recognised any more.
		_, said, _ = strings.Cut(said, "\n")
	}
	said = strings.TrimSpace(said)
	if said == "" {
		return msg
	}
	hidden := map[string]string{}
	for _, e := range env {
		name, v, _ := strings.Cut(e, "=")
		if name = strings.ToUpper(name); len(v) >= 8 && (strings.Contains(name, "TOKEN") || strings.Contains(name, "KEY") ||
			strings.Contains(name, "SECRET") || strings.Contains(name, "PASS")) {
			hidden[v] = name
		}
	}
	return msg + ": " + maskSecretText(said, hidden)
}
