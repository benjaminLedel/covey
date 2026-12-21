package runtimes

import (
	"fmt"
	"net/url"
	"regexp"
	"slices"
	"strings"

	"covey/internal/daemon"
)

// The endpoint behind a seat (#859): where a gateway engine's instance is, and
// which model ids and reasoning-effort levels are served there.
//
// It sits on the seat because the seat holds the credential, and the two are
// one fact: a token is valid at one address, and sent to another it is a token
// handed to a third party. Only an engine that declares a configurable endpoint
// (daemon.RuntimeEndpoint) takes any of this — for every other engine the three
// fields stay empty and are refused when set, rather than stored where nothing
// reads them.

// Endpoint is the seat's word on the instance behind its engine. Every field
// may be empty, and empty means "the engine's own": its default address, its
// declared models, its declared effort levels.
type Endpoint struct {
	BaseURL string `json:"base_url"`
	// Models are the ids served at the endpoint. THE FIRST IS THE DEFAULT — the
	// same convention the engine's own list carries.
	Models []string `json:"models"`
	// EffortLevels are the reasoning-effort levels the endpoint accepts, in
	// ascending order.
	EffortLevels []string `json:"effort_levels"`
}

// InvalidEndpoint: the endpoint was refused; the reason is addressed to whoever
// entered it, and the API answers 400 with it.
type InvalidEndpoint struct{ Reason string }

func (e *InvalidEndpoint) Error() string { return e.Reason }

const (
	maxEndpointModels = 64
	maxEndpointLevels = 16
)

// A model id and an effort level both end up as the VALUE OF A FLAG on the
// engine's command line (`--model`, `--effort`). Neither may begin with a
// dash — that would be read as another flag — and neither needs anything
// beyond what ids look like in practice: `Qwen/Qwen3-Coder`, `gpt-oss-120b`,
// `/models/served-name`, `org/model:tag`.
var (
	modelID     = regexp.MustCompile(`^[A-Za-z0-9/][A-Za-z0-9._:/@+-]{0,199}$`)
	effortLevel = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$`)
)

// NormalizeEndpoint validates an endpoint for an engine and returns it in the
// form that is stored: trimmed, without a trailing slash, lists without
// duplicates and never nil.
func NormalizeEndpoint(engine string, in Endpoint) (Endpoint, error) {
	out := Endpoint{
		BaseURL:      strings.TrimRight(strings.TrimSpace(in.BaseURL), "/"),
		Models:       cleanList(in.Models),
		EffortLevels: cleanList(in.EffortLevels),
	}
	if out.BaseURL == "" && len(out.Models) == 0 && len(out.EffortLevels) == 0 {
		return out, nil // clearing is always allowed, on every engine
	}
	d, ok := daemon.Describe(engine)
	if !ok {
		return Endpoint{}, fmt.Errorf("unknown engine: %s", engine)
	}
	if !d.Endpoint.Configurable() {
		return Endpoint{}, fmt.Errorf("the engine %s talks to one provider and has no configurable endpoint — "+
			"an endpoint of your own belongs on a seat of a gateway engine", engine)
	}
	if out.BaseURL != "" {
		u, err := url.Parse(out.BaseURL)
		switch {
		case err != nil || u.Host == "":
			return Endpoint{}, fmt.Errorf("the endpoint has to be a URL like https://llm.example.org or http://10.0.0.5:8000")
		case u.Scheme != "http" && u.Scheme != "https":
			return Endpoint{}, fmt.Errorf("the endpoint has to start with http:// or https://")
		case u.User != nil:
			// A credential in the URL would be stored in the clear and shown on
			// the seat. The token is the seat's credential, from the secret store.
			return Endpoint{}, fmt.Errorf("the endpoint must not carry a user or password — the token is the seat's credential")
		case u.RawQuery != "" || u.Fragment != "":
			return Endpoint{}, fmt.Errorf("the endpoint is a base URL, without ? or #")
		}
	}
	if len(out.Models) > maxEndpointModels {
		return Endpoint{}, fmt.Errorf("at most %d models per seat", maxEndpointModels)
	}
	for _, m := range out.Models {
		if !modelID.MatchString(m) {
			return Endpoint{}, fmt.Errorf("%q is not a model id (letters, digits and . _ : / @ + -, not starting with -)", m)
		}
	}
	if len(out.EffortLevels) > maxEndpointLevels {
		return Endpoint{}, fmt.Errorf("at most %d effort levels per seat", maxEndpointLevels)
	}
	for _, l := range out.EffortLevels {
		if !effortLevel.MatchString(l) {
			return Endpoint{}, fmt.Errorf("%q is not an effort level (letters, digits and . _ -)", l)
		}
	}
	return out, nil
}

// cleanList trims, drops empties and duplicates, and keeps the order — the
// order of models is their precedence.
func cleanList(in []string) []string {
	out := make([]string, 0, len(in))
	for _, v := range in {
		if v = strings.TrimSpace(v); v != "" && !slices.Contains(out, v) {
			out = append(out, v)
		}
	}
	return out
}

// Endpoint returns the seat's stored word on its endpoint.
func (r Runtime) Endpoint() Endpoint {
	return Endpoint{BaseURL: r.BaseURL, Models: r.Models, EffortLevels: r.EffortLevels}
}

// ModelsInEffect are the model ids an agent on this seat may run: the seat's
// own where it names any, the engine's declaration otherwise. Empty means
// neither declares a list — then anything is accepted, as in front of a single
// provider.
func (r Runtime) ModelsInEffect() []string {
	if len(r.Models) > 0 {
		return r.Models
	}
	return daemon.Models(r.Engine)
}

// EffortLevelsInEffect are the reasoning-effort levels an agent on this seat
// may be set to: the seat's own where it names any, the engine's otherwise.
func (r Runtime) EffortLevelsInEffect() []string {
	if len(r.EffortLevels) > 0 {
		return r.EffortLevels
	}
	return daemon.EffortLevels(r.Engine)
}

// AcceptsModel reports whether a model id is valid on this seat. The empty id
// always is — it means the default, the first of the list in effect.
func (r Runtime) AcceptsModel(model string) bool {
	if len(r.Models) == 0 {
		return daemon.AcceptsModel(r.Engine, model)
	}
	return model == "" || slices.Contains(r.Models, model)
}

// AcceptsEffort reports whether a reasoning-effort level is valid on this seat.
// The empty level always is: the endpoint's own default.
func (r Runtime) AcceptsEffort(level string) bool {
	if len(r.EffortLevels) == 0 {
		return daemon.AcceptsEffort(r.Engine, level)
	}
	return level == "" || slices.Contains(r.EffortLevels, level)
}
