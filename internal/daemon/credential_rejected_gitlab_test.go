package daemon

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/benjaminLedel/covey-plugin-pack/gitlab"
	"github.com/benjaminLedel/covey-plugin-sdk/target"
)

// The two halves meet by a method's name, which no compiler checks: the real
// plugin's 401 on an approval must not read as a refused token, and its 401
// anywhere else must.
func TestCredentialRejectedWithTheGitLabPlugin(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
	}))
	defer srv.Close()
	cred := target.Credential{BaseURL: srv.URL, Token: "test"}
	for action, want := range map[string]bool{"approve_mr": false, "get_merge_request": true} {
		_, err := gitlab.System{}.Execute(context.Background(), action, []byte(`{"project_id":1,"mr_iid":2}`), cred)
		if err == nil {
			t.Fatalf("%s: a 401 is an error", action)
		}
		if got := CredentialRejected(err); got != want {
			t.Errorf("%s: rejected=%v, want %v (%v)", action, got, want, err)
		}
	}
}
