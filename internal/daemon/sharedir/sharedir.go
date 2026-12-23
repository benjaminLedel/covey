// Package sharedir names where a folder somebody shares with an agent lies in
// the agent's home (#885), and the note beside it that says what it is. Three
// sides need the same answer: whoever keeps a folder in step, the host that
// mounts one, and the daemon that tells the agent.
package sharedir

// Root is the directory in the home that holds the shared folders.
const Root = "shared"

// NotesDir holds one note per folder kept in step, <name>.json, beside the folders and not
// in them: a folder's content is its owner's.
const NotesDir = Root + "/.covey"

// Note says what a shared folder is.
type Note struct {
	Name string `json:"name"`
	// ReadOnly: what the agent changes in it does not reach the person.
	ReadOnly bool `json:"read_only"`
	// OnComputer: the folder itself, on its owner's computer, not a copy.
	OnComputer bool `json:"on_computer"`
	// Mark grows with every change made to the copy from the computer.
	Mark int64 `json:"mark,omitempty"`
}

// Env carries the notes of the folders a host mounted, as a JSON list. They
// are true for this one start only, so they are not written into the home.
const Env = "COVEY_SHARES"
