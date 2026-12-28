package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"net/http"
	"os"
	"time"

	"covey/internal/configsource"
	"covey/internal/identity"
	"covey/internal/orgconfig"
	"covey/internal/orgrepo"
)

/* The connected repository (#982, spec/02): covey reads it, shows what it
   would change, and applies it when an org_admin says so.

   The plan and its steps are those of `covey config`. They reach this API the
   way the command does, only without the network in between, as the person who
   approved the plan. So the roles, the checks and the audit trail are the same
   ones, and there is no second way to write a configuration. */

const insideKey ctxKey = "inside"

// insideTransport answers a request with this server's own API. The principal
// travels in the context, where nothing from outside can put one.
type insideTransport struct {
	s      *Server
	p      identity.Principal
	origin *http.Request
}

func (t insideTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	in := r.Clone(context.WithValue(r.Context(), insideKey, t.p))
	if in.Body == nil {
		in.Body = http.NoBody
	}
	in.RequestURI = in.URL.RequestURI()
	// The audit trail names where the person sits, not covey itself.
	in.RemoteAddr = t.origin.RemoteAddr
	for _, h := range []string{"X-Forwarded-For", "X-Real-Ip"} {
		if v := t.origin.Header.Values(h); len(v) > 0 {
			in.Header[h] = v
		}
	}
	w := &heldAnswer{header: http.Header{}}
	t.s.inside.ServeHTTP(w, in)
	if w.status == 0 {
		w.status = http.StatusOK
	}
	return &http.Response{
		StatusCode: w.status, Status: http.StatusText(w.status), Proto: "HTTP/1.1", ProtoMajor: 1, ProtoMinor: 1,
		Header: w.header, Body: io.NopCloser(&w.body), ContentLength: int64(w.body.Len()), Request: r,
	}, nil
}

type heldAnswer struct {
	header http.Header
	status int
	body   bytes.Buffer
}

func (w *heldAnswer) Header() http.Header { return w.header }
func (w *heldAnswer) WriteHeader(status int) {
	if w.status == 0 {
		w.status = status
	}
}
func (w *heldAnswer) Write(b []byte) (int, error) {
	w.WriteHeader(http.StatusOK)
	return w.body.Write(b)
}

// orgRepoFor checks what every one of these calls needs. A key may not connect
// a repository: whoever got hold of one could otherwise hand the organisation
// to a repository of their own.
func (s *Server) orgRepoFor(w http.ResponseWriter, r *http.Request) (identity.Principal, bool) {
	p := principalFrom(r)
	if s.Repos == nil {
		writeErr(w, http.StatusServiceUnavailable, "repositories cannot be connected on this installation")
		return p, false
	}
	if p.ViaAPIKey {
		writeErr(w, http.StatusForbidden, "a repository is connected and applied by a person who is signed in, not with an API key")
		return p, false
	}
	return p, true
}

func (s *Server) handleGetOrgRepo(w http.ResponseWriter, r *http.Request) {
	p, ok := s.orgRepoFor(w, r)
	if !ok {
		return
	}
	c, err := s.Repos.Get(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"connection": c})
}

func (s *Server) handleConnectOrgRepo(w http.ResponseWriter, r *http.Request) {
	p, ok := s.orgRepoFor(w, r)
	if !ok {
		return
	}
	var in struct {
		Provider string `json:"provider"`
		URL      string `json:"url"`
		Branch   string `json:"branch"`
		Subdir   string `json:"subdir"`
		// Token: nil keeps the stored one, "" is a repository read without.
		Token *string `json:"token"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	c, err := orgrepo.Connection{Provider: in.Provider, URL: in.URL, Branch: in.Branch, Subdir: in.Subdir}.Clean()
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	if in.Token != nil {
		c = c.WithToken(*in.Token)
	} else if old, err := s.Repos.Get(r.Context(), p.OrgID); err != nil {
		mapErr(w, err)
		return
	} else if old != nil && old.HasToken {
		if !old.SameHost(c) {
			writeErr(w, http.StatusBadRequest, "the repository moves to another host — enter its token again")
			return
		}
		c = old.Moved(c)
	}
	src, err := configsource.Get(r.Context(), s.Pool, p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	if src != nil && !src.Connection {
		writeErr(w, http.StatusLocked, configsource.ErrHeld.Error())
		return
	}
	// Asked before it is stored: a connection that cannot be read is none.
	if _, err := s.RepoFetch.Head(r.Context(), c); err != nil {
		writeErr(w, http.StatusBadGateway, err.Error())
		return
	}
	if err := s.Repos.Exclusive(r.Context(), p.OrgID, func() error { return s.Repos.Put(r.Context(), p.OrgID, c) }); err != nil {
		repoErr(w, err)
		return
	}
	s.handleGetOrgRepo(w, r)
}

func (s *Server) handleDisconnectOrgRepo(w http.ResponseWriter, r *http.Request) {
	p, ok := s.orgRepoFor(w, r)
	if !ok {
		return
	}
	if err := s.Repos.Exclusive(r.Context(), p.OrgID, func() error { return s.Repos.Remove(r.Context(), p.OrgID) }); err != nil {
		repoErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"connection": nil})
}

type repoStep struct {
	Op     string `json:"op"` // add | change | remove
	Object string `json:"object"`
	Detail string `json:"detail,omitempty"`
}

type repoPlan struct {
	Commit   orgrepo.Commit `json:"commit"`
	Steps    []repoStep     `json:"steps"`
	Kept     []string       `json:"kept"`
	Warnings []string       `json:"warnings"`
	// Fingerprint stands for what was shown. Applying asks for it back.
	Fingerprint string `json:"fingerprint"`

	plan *orgconfig.Plan
}

// invalidRepo is a directory that cannot be applied as it is.
type invalidRepo struct{ error }

func repoErr(w http.ResponseWriter, err error) {
	var invalid invalidRepo
	var api *orgconfig.APIError
	switch {
	case errors.Is(err, orgrepo.ErrBusy):
		writeErr(w, http.StatusConflict, err.Error())
	case errors.Is(err, configsource.ErrHeld):
		writeErr(w, http.StatusLocked, err.Error())
	case errors.As(err, &invalid):
		writeErr(w, http.StatusUnprocessableEntity, err.Error())
	case errors.As(err, &api):
		writeErr(w, http.StatusUnprocessableEntity, err.Error())
	default:
		mapErr(w, err)
	}
}

// planRepo reads a commit and compares it with the organisation. It changes
// nothing.
func (s *Server) planRepo(ctx context.Context, r *http.Request, p identity.Principal, c orgrepo.Connection, commit orgrepo.Commit) (*repoPlan, error) {
	dir, err := os.MkdirTemp("", "covey-repo-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	if err := s.RepoFetch.Download(ctx, c, commit.ID, dir); err != nil {
		return nil, invalidRepo{err}
	}
	cfg, err := orgconfig.Load(dir)
	if err != nil {
		return nil, invalidRepo{err}
	}
	p.FromRepository = true
	plan, err := orgconfig.MakePlan(ctx, orgconfig.NewClientOver(insideTransport{s, p, r}), cfg, orgconfig.Options{Connected: true})
	if err != nil {
		return nil, invalidRepo{err}
	}
	out := &repoPlan{Commit: commit, Steps: []repoStep{}, Kept: append([]string{}, plan.Kept...), Warnings: append([]string{}, plan.Warnings...), plan: plan}
	sum := sha256.New()
	_, _ = io.WriteString(sum, c.URL+"\x00"+c.Subdir+"\x00"+commit.ID)
	for _, st := range plan.Steps {
		op := map[orgconfig.Op]string{orgconfig.Create: "add", orgconfig.Update: "change", orgconfig.Remove: "remove"}[st.Op]
		out.Steps = append(out.Steps, repoStep{Op: op, Object: st.Object, Detail: st.Detail})
		_, _ = io.WriteString(sum, "\x00"+st.String())
	}
	out.Fingerprint = hex.EncodeToString(sum.Sum(nil))
	return out, nil
}

// connectedRepo is the connection and the newest commit of its branch.
func (s *Server) connectedRepo(w http.ResponseWriter, ctx context.Context, p identity.Principal) (*orgrepo.Connection, orgrepo.Commit, bool) {
	c, err := s.Repos.Get(ctx, p.OrgID)
	if err != nil {
		mapErr(w, err)
		return nil, orgrepo.Commit{}, false
	}
	if c == nil {
		writeErr(w, http.StatusNotFound, "no repository is connected")
		return nil, orgrepo.Commit{}, false
	}
	head, err := s.RepoFetch.Head(ctx, *c)
	if err != nil {
		writeErr(w, http.StatusBadGateway, err.Error())
		return nil, orgrepo.Commit{}, false
	}
	return c, head, true
}

func (s *Server) handlePlanOrgRepo(w http.ResponseWriter, r *http.Request) {
	p, ok := s.orgRepoFor(w, r)
	if !ok {
		return
	}
	c, head, ok := s.connectedRepo(w, r.Context(), p)
	if !ok {
		return
	}
	plan, err := s.planRepo(r.Context(), r, p, *c, head)
	if err != nil {
		repoErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, plan)
}

const applyWithin = 10 * time.Minute

// handleApplyOrgRepo carries out the plan that was shown. What is approved is
// one commit and one set of changes: if the branch or the organisation has
// moved on since, the plan is shown anew instead.
func (s *Server) handleApplyOrgRepo(w http.ResponseWriter, r *http.Request) {
	p, ok := s.orgRepoFor(w, r)
	if !ok {
		return
	}
	var in struct {
		Fingerprint string `json:"fingerprint"`
	}
	if err := readJSON(r, &in); err != nil || in.Fingerprint == "" {
		writeErr(w, http.StatusBadRequest, "expected the fingerprint of the plan that was shown")
		return
	}
	// A closed browser window does not stop it half way.
	ctx, cancel := context.WithTimeout(context.WithoutCancel(r.Context()), applyWithin)
	defer cancel()
	err := s.Repos.Exclusive(ctx, p.OrgID, func() error {
		c, head, ok := s.connectedRepo(w, ctx, p)
		if !ok {
			return nil
		}
		if head.ID != r.PathValue("commit") {
			writeErr(w, http.StatusConflict, "the branch has moved on since the plan was shown — look at the new one")
			return nil
		}
		plan, err := s.planRepo(ctx, r, p, *c, head)
		if err != nil {
			return err
		}
		if plan.Fingerprint != in.Fingerprint {
			writeErr(w, http.StatusConflict, "the organisation has changed since the plan was shown — look at the new one")
			return nil
		}
		// Closed first, so that nobody edits what is about to be written.
		if err := configsource.CloseByConnection(ctx, s.Pool, p.OrgID, c.URL); err != nil {
			return err
		}
		before := len(plan.plan.Warnings)
		failed := plan.plan.Apply(ctx, io.Discard)
		if err := s.Repos.Applied(ctx, p.OrgID, head.ID, p.Email, failed); err != nil {
			return err
		}
		if failed != nil {
			return invalidRepo{failed}
		}
		writeJSON(w, http.StatusOK, map[string]any{"changes": len(plan.Steps), "warnings": append([]string{}, plan.plan.Warnings[before:]...)})
		return nil
	})
	if err != nil {
		repoErr(w, err)
	}
}
