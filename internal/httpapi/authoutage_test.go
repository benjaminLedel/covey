package httpapi

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// A database that cannot be reached says nothing about a key or a session
// (#877): the answer is a 503, and the request does not get through.
func TestAuthDuringOutageIsNot401(t *testing.T) {
	// Port 1 refuses; the pool connects only when it is asked.
	pool, err := pgxpool.New(t.Context(), "postgres://covey:x@127.0.0.1:1/covey?connect_timeout=2")
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	s := &Server{Pool: pool}
	h := s.auth(func(http.ResponseWriter, *http.Request) { t.Error("the request got through") })

	for name, set := range map[string]func(*http.Request){
		"api key": func(r *http.Request) { r.Header.Set("Authorization", "Bearer "+apiKeyPrefix+"example") },
		"session": func(r *http.Request) { r.AddCookie(&http.Cookie{Name: "covey_session", Value: "example"}) },
	} {
		t.Run(name, func(t *testing.T) {
			r := httptest.NewRequest(http.MethodGet, "/api/v1/agents", nil)
			set(r)
			w := httptest.NewRecorder()
			h.ServeHTTP(w, r)
			if w.Code != http.StatusServiceUnavailable {
				t.Fatalf("got %d %s, want 503", w.Code, w.Body)
			}
		})
	}
}
