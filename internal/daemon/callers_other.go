//go:build !linux && !darwin

package daemon

// Sandboxes run on Linux and macOS. A daemon built for another system serves
// development only and cannot name the process behind a connection.
const callersKnown = false

func socketOwners(int, int) []int { return nil }

func parentOf(int) int { return 0 }
