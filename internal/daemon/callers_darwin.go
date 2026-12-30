package daemon

import (
	"context"
	"fmt"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

// callersKnown: the platform can name the process behind a connection.
const callersKnown = true

// socketOwners are the processes holding the client end of a loopback
// connection from port peer to port local. macOS has no table to read, lsof is
// what the system ships for the question.
func socketOwners(peer, local int) []int {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	// lsof ends with 1 when some of what it was asked for is missing; what it
	// found is on stdout either way.
	out, _ := exec.CommandContext(ctx, "/usr/sbin/lsof", "-nP", "-w", // #nosec G204 -- two numbers
		"-iTCP:"+strconv.Itoa(peer), "-Fpn").Output()
	arrow := fmt.Sprintf(":%d->", peer)
	var pids []int
	pid := 0
	for _, line := range strings.Split(string(out), "\n") {
		switch {
		case strings.HasPrefix(line, "p"):
			pid, _ = strconv.Atoi(line[1:])
		case strings.HasPrefix(line, "n") && strings.Contains(line, arrow) &&
			strings.HasSuffix(line, ":"+strconv.Itoa(local)):
			if pid > 0 && (len(pids) == 0 || pids[len(pids)-1] != pid) {
				pids = append(pids, pid)
			}
		}
	}
	return pids
}

func parentOf(pid int) int {
	p, err := unix.SysctlKinfoProc("kern.proc.pid", pid)
	if err != nil {
		return 0
	}
	return int(p.Eproc.Ppid)
}
