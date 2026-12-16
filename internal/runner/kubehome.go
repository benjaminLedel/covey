//go:build kubernetes

package runner

import (
	"archive/tar"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sync"
	"time"

	"covey/internal/homestore"
	"github.com/google/uuid"
	v1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	meta "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes/scheme"
	"k8s.io/client-go/tools/remotecommand"
)

type frame struct {
	Method, Hash, Err string
	Hashes            []string
	Found             map[string]bool
	Bytes             []byte
	Msg               *Message
}

// One request per exec. No listener, cluster token, runner token or bucket
// credentials in the helper. Only the runner initiates the stream.
type homePipe struct {
	mu  sync.Mutex
	in  *json.Decoder
	out *json.Encoder
}

func (p *homePipe) ask(q frame) (frame, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	var a frame
	if err := p.out.Encode(q); err != nil {
		return a, err
	}
	if err := p.in.Decode(&a); err != nil {
		return a, err
	}
	if a.Err != "" {
		if a.Err == homestore.ErrNotFound.Error() {
			return a, homestore.ErrNotFound
		}
		return a, errors.New(a.Err)
	}
	return a, nil
}
func (p *homePipe) HasMany(_ context.Context, _ uuid.UUID, h []string) (map[string]bool, error) {
	a, e := p.ask(frame{Method: "has", Hashes: h})
	return a.Found, e
}
func (p *homePipe) Has(ctx context.Context, id uuid.UUID, h string) (bool, error) {
	a, e := p.HasMany(ctx, id, []string{h})
	return a[h], e
}
func (p *homePipe) Get(_ context.Context, _ uuid.UUID, h string) (io.ReadCloser, error) {
	a, e := p.ask(frame{Method: "get", Hash: h})
	return io.NopCloser(bytes.NewReader(a.Bytes)), e
}
func (p *homePipe) Put(_ context.Context, _ uuid.UUID, h string, r io.Reader) error {
	b, e := io.ReadAll(r)
	if e != nil {
		return e
	}
	_, e = p.ask(frame{Method: "put", Hash: h, Bytes: b})
	return e
}
func (p *homePipe) Delete(context.Context, uuid.UUID, string) error { return errors.ErrUnsupported }
func (p *homePipe) List(context.Context, uuid.UUID) ([]string, error) {
	return nil, errors.ErrUnsupported
}
func (p *homePipe) Send(_ context.Context, m Message) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.out.Encode(frame{Msg: &m})
}
func (p *homePipe) Receive(context.Context) (Message, error) { return Message{}, errors.ErrUnsupported }
func (p *homePipe) Close() error                             { return nil }

func HomeHelper(ctx context.Context, mode string) error {
	switch mode {
	case "idle":
		<-ctx.Done()
		return ctx.Err()
	case "gate":
		for i := 0; i < 1800; i++ {
			if _, e := os.Stat("/stage/ready"); e == nil {
				time.Sleep(time.Second) // let the exec stream flush before PID 1 exits
				return nil
			}
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-time.After(time.Second):
			}
		}
		return errors.New("runner did not complete initialization")
	case "engine":
		if e := os.MkdirAll("/stage/engine", 0755); e != nil {
			return e
		}
		return unpackEngine(os.Stdin)
	case "home":
		p := &homePipe{in: json.NewDecoder(os.Stdin), out: json.NewEncoder(os.Stdout)}
		var q homeRequest
		if err := p.in.Decode(&q); err != nil {
			return err
		}
		return serveHome(ctx, p, q, "/volume")
	}
	return errors.ErrUnsupported
}
func serveHome(ctx context.Context, p *homePipe, q homeRequest, dir string) error {
	local := &Docker{DataDir: dir}
	home, _, _ := local.AgentHome(q.Agent)
	if err := os.MkdirAll(home, 0700); err != nil {
		return err
	}
	n := NewNode(uuid.Nil, uuid.Nil, local, nil)
	n.Blobs = p
	switch {
	case q.Restore != nil:
		if !n.restoreHome(ctx, p, "", *q.Restore) {
			return errors.New("restore failed")
		}
		if homestore.InUseSince(home).IsZero() {
			homestore.MarkInUse(home)
		}
		if err := os.WriteFile("/stage/ready", nil, 0600); err != nil {
			return err
		}
	case q.Sync != nil:
		n.sync(ctx, p, "", *q.Sync)
	case q.Op != nil:
		q.Op.Window = 0
		n.homeOp(ctx, p, "", *q.Op)
	default:
		return errors.ErrUnsupported
	}
	return p.out.Encode(frame{Method: "done"})
}
func unpackEngine(r io.Reader) error {
	root, err := os.OpenRoot("/stage/engine")
	if err != nil {
		return err
	}
	defer root.Close()
	t := tar.NewReader(r)
	for {
		h, e := t.Next()
		if e == io.EOF {
			return nil
		}
		if e != nil {
			return e
		}
		if !filepath.IsLocal(h.Name) {
			return errors.New("invalid engine path")
		}
		switch h.Typeflag {
		case tar.TypeDir:
			e = root.MkdirAll(h.Name, 0755)
		case tar.TypeReg:
			var f *os.File
			f, e = root.OpenFile(h.Name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, os.FileMode(h.Mode)&0755)
			if e == nil {
				_, e = io.Copy(f, t)
				e = errors.Join(e, f.Close())
			}
		default:
			return fmt.Errorf("unsupported engine entry %s", h.Name)
		}
		if e != nil {
			return e
		}
	}
}
func (k *Kubernetes) exec(ctx context.Context, pod, container, mode string, in io.Reader, out io.Writer) error {
	url := k.core.RESTClient().Post().Namespace(k.ns).Resource("pods").Name(pod).SubResource("exec").VersionedParams(&v1.PodExecOptions{Container: container, Command: []string{"/runner", mode}, Stdin: true, Stdout: true, Stderr: true}, scheme.ParameterCodec).URL()
	x, e := remotecommand.NewWebSocketExecutor(k.config, "GET", url.String())
	if e != nil {
		return e
	}
	return x.StreamWithContext(ctx, remotecommand.StreamOptions{Stdin: in, Stdout: out, Stderr: io.Discard})
}
func (k *Kubernetes) remoteHome(ctx context.Context, n *Node, t Transport, id string, q homeRequest) error {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Minute)
	defer cancel()
	name := agentName(q.Agent)
	pod, e := k.core.Pods(k.ns).Get(ctx, name, meta.GetOptions{})
	if apierrors.IsNotFound(e) {
		claim, err := k.core.PersistentVolumeClaims(k.ns).Get(ctx, name, meta.GetOptions{})
		if err != nil {
			e = err
			return fmt.Errorf("home unavailable: %w", e)
		}
		if claim.Labels[runnerKey] != k.runner || claim.Labels[agentKey] != q.Agent.String() {
			return errors.New("foreign volume")
		}
		pod = k.homePod(q.Agent)
		pod, e = k.core.Pods(k.ns).Create(ctx, pod, meta.CreateOptions{})
		if e != nil {
			return e
		}
		defer k.discard(pod)
		_, e = k.await(ctx, pod, "home")
	}
	if e != nil {
		return e
	}
	if pod.Labels[runnerKey] != k.runner {
		return errors.New("foreign home")
	}
	err := k.exchange(ctx, n, t, id, q, pod.Name, "home")
	if err != nil && q.Sync != nil {
		k.stats.syncErrors.Add(1)
	}
	return err
}
func (k *Kubernetes) exchange(ctx context.Context, n *Node, t Transport, id string, q homeRequest, pod, container string) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	in, send := io.Pipe()
	recv, out := io.Pipe()
	defer send.Close()
	defer recv.Close()
	stop := context.AfterFunc(ctx, func() {
		recv.CloseWithError(ctx.Err())
		send.CloseWithError(ctx.Err())
	})
	defer stop()
	go func() {
		err := k.exec(ctx, pod, container, "home", in, out)
		in.CloseWithError(err)
		out.CloseWithError(err)
	}()
	return exchangeHome(ctx, n, t, id, q, recv, send)
}
func exchangeHome(ctx context.Context, n *Node, t Transport, id string, q homeRequest, recv io.Reader, send io.Writer) error {
	enc, dec := json.NewEncoder(send), json.NewDecoder(recv)
	if e := enc.Encode(q); e != nil {
		return e
	}
	var synced *Message
	var flow *stream
	if q.Op != nil {
		flow = n.openStream(id, q.Op.Window)
		defer n.closeStream(id)
	}
	for {
		var f, a frame
		if e := dec.Decode(&f); e != nil {
			return fmt.Errorf("home channel: %w", e)
		}
		if f.Msg != nil {
			m := *f.Msg
			m.ID = id
			switch m.Type {
			case TypeHomeResult:
				if flow == nil {
					return errors.ErrUnsupported
				}
				r, e := decode[HomeResult](m)
				if e != nil {
					return e
				}
				if len(r.Data) > 0 && !flow.take(ctx) {
					return context.Canceled
				}
			case TypeSandboxFailed:
				r, _ := decode[SandboxResult](m)
				return errors.New(r.Err)
			case TypeHomeSynced:
				r, e := decode[HomeSynced](m)
				if e != nil {
					return e
				}
				if k, ok := n.provider.(*Kubernetes); ok && r.Err != "" {
					k.stats.syncErrors.Add(1)
				}
				if r.AgentID != q.Agent {
					return errors.New("wrong home")
				}
				if q.Sync != nil {
					// Commit the reply only once the helper has finished the exchange.
					if synced != nil {
						return errors.New("duplicate sync reply")
					}
					synced = &m
					continue
				}
				if q.Restore == nil {
					return errors.ErrUnsupported
				}
				m.ID = ""
				if e = n.send(ctx, t, m); e != nil {
					n.keep(m)
				}
				continue
			case TypeProgress:
			default:
				return fmt.Errorf("unexpected home message %q", m.Type)
			}
			if e := n.send(ctx, t, m); e != nil && m.Type != TypeProgress {
				return e
			}
			continue
		}
		if f.Method == "done" {
			if q.Sync != nil {
				if synced == nil {
					return errors.New("missing sync reply")
				}
				if err := n.send(ctx, t, *synced); err != nil {
					n.keep(*synced)
				}
			}
			return nil
		}
		if q.Op != nil || n.Blobs == nil {
			return errors.ErrUnsupported
		}
		var err error
		switch f.Method {
		case "has":
			a.Found, err = homestore.AskAll(ctx, n.Blobs, n.OrgID, f.Hashes)
		case "get":
			var r io.ReadCloser
			r, err = n.Blobs.Get(ctx, n.OrgID, f.Hash)
			if err == nil {
				a.Bytes, err = io.ReadAll(r)
				r.Close()
			}
		case "put":
			err = n.Blobs.Put(ctx, n.OrgID, f.Hash, bytes.NewReader(f.Bytes))
		default:
			return errors.ErrUnsupported
		}
		if err != nil {
			a.Err = err.Error()
		}
		if e := enc.Encode(a); e != nil {
			return e
		}
	}
}
