package netguard

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"testing"
)

// Behind a proxy the socket connects to the proxy, so the destination has to be
// checked before the request is handed over (#1008).
func TestDestinationsBehindAProxy(t *testing.T) {
	proxied := errors.New("handed to the proxy")
	next := roundTripper(func(*http.Request) (*http.Response, error) { return nil, proxied })
	pool := splitPool{plain: next, guarded: next, public: next}
	plain, own, public := context.Background(), Guard(context.Background()), GuardPublic(context.Background())
	for _, tc := range []struct {
		name    string
		ctx     context.Context
		target  string
		refused bool
	}{
		{"link-local", own, "https://169.254.169.254/latest", true},
		{"loopback", own, "http://127.0.0.1:5432/", true},
		{"loopback, IPv6", own, "http://[::1]/", true},
		{"mapped IPv4", own, "http://[::ffff:169.254.169.254]/", true},
		{"a name for loopback", own, "http://localhost./", true},
		{"decimal", own, "http://2852039166/", true},
		{"hex", own, "http://0xa9fea9fe/", true},
		{"short form", own, "http://127.1/", true},
		{"private range", own, "https://10.1.2.3/", false},
		{"private range, public only", public, "https://10.1.2.3/", true},
		{"public address", public, "https://8.8.8.8/", false},
		{"a name only the proxy knows", own, "https://intranet.example.invalid/", false},
		{"not guarded", plain, "http://169.254.169.254/", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			body := &closeNote{}
			req, err := http.NewRequestWithContext(tc.ctx, http.MethodPost, tc.target, body)
			if err != nil {
				t.Fatal(err)
			}
			want := proxied
			if tc.refused {
				want = ErrRefused
			}
			if _, err = pool.RoundTrip(req); !errors.Is(err, want) {
				t.Errorf("got %v, want %v", err, want)
			}
			if tc.refused && !body.closed {
				t.Error("the body of a refused request stays open")
			}
		})
	}
}

// Both transports carry the check. Go reads the proxy variables once per
// process, so the requests are made in a child that starts with them.
func TestTransportsRefuseBeforeTheProxyIsAsked(t *testing.T) {
	const childVar = "NETGUARD_TEST_CHILD"
	if os.Getenv(childVar) != "" {
		if err := SetAllow("127.0.0.1"); err != nil { // the proxy of this test
			t.Fatal(err)
		}
		for name, rt := range map[string]http.RoundTripper{"Transport": Transport(), "TransportTLS": TransportTLS(nil)} {
			for level, ctx := range map[string]context.Context{"guard": Guard(context.Background()), "public": GuardPublic(context.Background())} {
				req, _ := http.NewRequestWithContext(ctx, http.MethodGet, "https://169.254.169.254/", nil)
				resp, err := rt.RoundTrip(req)
				if err == nil {
					resp.Body.Close()
				}
				if !errors.Is(err, ErrRefused) {
					t.Errorf("%s, %s: %v", name, level, err)
				}
			}
		}
		return
	}
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Errorf("the proxy was asked for %s %s", r.Method, r.Host)
		w.WriteHeader(http.StatusForbidden)
	}))
	defer proxy.Close()
	child := exec.Command(os.Args[0], "-test.run=^TestTransportsRefuseBeforeTheProxyIsAsked$") // #nosec G204 — this test binary itself
	child.Env = append(os.Environ(), childVar+"=1",
		"HTTPS_PROXY="+proxy.URL, "https_proxy="+proxy.URL, "NO_PROXY=", "no_proxy=")
	if out, err := child.CombinedOutput(); err != nil {
		t.Errorf("child: %v\n%s", err, out)
	}
}

type roundTripper func(*http.Request) (*http.Response, error)

func (f roundTripper) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

type closeNote struct{ closed bool }

func (*closeNote) Read([]byte) (int, error) { return 0, io.EOF }
func (c *closeNote) Close() error           { c.closed = true; return nil }
