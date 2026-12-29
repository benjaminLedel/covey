package netguard

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"testing"
)

// Behind a proxy the socket connects to the proxy, so the destination has to be
// checked before the request is handed over (#1008).
func TestGuardProxyChecksTheDestination(t *testing.T) {
	proxy, _ := url.Parse("http://proxy.example.org:3128")
	hand := guardProxy(http.ProxyURL(proxy))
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
			req, err := http.NewRequestWithContext(tc.ctx, http.MethodGet, tc.target, nil)
			if err != nil {
				t.Fatal(err)
			}
			via, err := hand(req)
			if tc.refused {
				if !errors.Is(err, ErrRefused) || via != nil {
					t.Errorf("handed over: via=%v err=%v", via, err)
				}
				return
			}
			if err != nil || via == nil {
				t.Errorf("kept from the proxy: via=%v err=%v", via, err)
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
