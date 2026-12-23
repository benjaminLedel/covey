//go:build !darwin

package runner

import "errors"

// UseNative: only macOS has the sandbox this needs.
func (n *Node) UseNative(string) error {
	return errors.New("agents run without Docker on macOS only")
}
