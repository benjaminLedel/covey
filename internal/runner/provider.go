package runner

import (
	"context"
	"covey/internal/sandbox"
	"github.com/google/uuid"
)

// sandboxProvider owns sandbox resources. The node owns protocol ordering and replies.
type sandboxProvider interface {
	Start(context.Context, StartSandbox) (string, []sandbox.ServiceRun, error)
	Stop(context.Context, string) error
	Running(context.Context) ([]RunningSandbox, error)
	Wait(context.Context, string) string
	AddServices(context.Context, uuid.UUID, string, []sandbox.Service) ([]sandbox.ServiceRun, error)
	Check(context.Context, Check) ([]string, map[string]bool)
	Pull(context.Context, string) (string, error)
	PullWatched(context.Context, string, func(PullProgress)) (string, error)
	HasImage(context.Context, string) bool
	imageIDOf(context.Context, string) string
	workDir() string
}

func (d *Docker) workDir() string { return d.DataDir }

// imageless is a provider that starts no container and so no image.
type imageless interface{ imageless() }

// A remote home is never mounted into the runner. Its helper operates on
// just one volume and reaches the block store over the runner's pipe.
type remoteHomes interface {
	remoteHome(context.Context, *Node, Transport, string, homeRequest) error
}

type homeRequest struct {
	Agent   uuid.UUID
	Op      *HomeOp
	Sync    *SyncHome
	Restore *StartSandbox
}
