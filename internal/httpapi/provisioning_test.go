package httpapi

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"covey/internal/orchestrator"
)

// A failed provisioning at hiring answers with the system and the reason: an
// incomplete setup is the organisation's to fix (412), a target system that
// refused is a bad gateway (502), anything else goes the usual way.
func TestProvisionErrStatus(t *testing.T) {
	cases := []struct {
		err  error
		want int
		text string
	}{
		{&orchestrator.ProvisionError{System: "gitlab", Label: "GitLab", Reason: "the organisation secret gitlab_url is missing", Precondition: true},
			http.StatusPreconditionFailed, "GitLab"},
		{&orchestrator.ProvisionError{System: "gitlab", Label: "GitLab", Reason: "HTTP 403"}, http.StatusBadGateway, "HTTP 403"},
		{errors.New("database down"), http.StatusInternalServerError, ""},
	}
	for _, c := range cases {
		rec := httptest.NewRecorder()
		provisionErr(rec, c.err)
		if rec.Code != c.want {
			t.Errorf("%v: status %d, want %d", c.err, rec.Code, c.want)
		}
		if c.text != "" && (!strings.Contains(rec.Body.String(), c.text) || !strings.Contains(rec.Body.String(), "not hired")) {
			t.Errorf("%v: body %q", c.err, rec.Body.String())
		}
	}
}

// Switching provisioning needs a body that says which way.
func TestSetAccessProvisioningRefusesAnEmptyBody(t *testing.T) {
	rec := httptest.NewRecorder()
	(&Server{}).handleSetAccessProvisioning(rec, httptest.NewRequest(http.MethodPatch, "/api/v1/org/access-provisioning", strings.NewReader(`{}`)))
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("status %d", rec.Code)
	}
}
