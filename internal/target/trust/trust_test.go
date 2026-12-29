package trust

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"

	"covey/internal/netguard"
)

// The third capability that decides whether a plugin can come from the
// catalogue (spec/22): a target system behind a company CA. The plugin cannot
// build the trust store — it does not dial — so the host has to, from the
// credential. The test uses a server signed by a certificate no public
// authority knows, which is exactly the case.
func TestBrokeredCATrustsTheSystemAndNothingElse(t *testing.T) {
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, "ok")
	}))
	defer srv.Close()

	// The server's own certificate, in the shape an operator stores it as
	// <system>_ca.
	cert := srv.Certificate()
	caPEM := string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: cert.Raw}))

	// Without it: the connection fails, and it has to fail. A client that
	// trusted an unknown certificate would be the man in the middle this whole
	// mechanism exists to prevent.
	plain, err := Client("demo", 5*time.Second, "")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := plain.Get(srv.URL); err == nil {
		t.Fatal("a certificate nobody vouches for must not verify")
	}

	// With it: the same request works.
	withCA, err := Client("demo", 5*time.Second, caPEM)
	if err != nil {
		t.Fatal(err)
	}
	resp, err := withCA.Get(srv.URL)
	if err != nil {
		t.Fatalf("the brokered CA has to make the endpoint reachable: %v", err)
	}
	resp.Body.Close()

	// And it replaces the public roots rather than joining them: a client built
	// for one system trusts that system's signer and nobody else. Proven the
	// only way that means anything — with a certificate that is a perfectly
	// valid certificate and simply not this server's.
	stranger, err := Client("demo", 5*time.Second, selfSigned(t))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := stranger.Get(srv.URL); err == nil {
		t.Fatal("a client must not accept a server its brokered CA did not sign")
	}
}

// selfSigned mints a certificate that is valid in every way except the one that
// matters here: nobody in this test's trust store signed it.
func selfSigned(t *testing.T) string {
	t.Helper()
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: "somebody else"},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		IsCA:                  true,
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, pub, priv)
	if err != nil {
		t.Fatal(err)
	}
	return string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}))
}

// An unreadable certificate is an error, not a warning. Falling back to the
// system roots would connect to the wrong server successfully and say nothing.
func TestUnreadableCAIsRefused(t *testing.T) {
	_, err := Client("demo", time.Second, "not a certificate")
	if err == nil {
		t.Fatal("a PEM that is not one has to be refused")
	}
	if !strings.Contains(err.Error(), "demo_ca") {
		t.Errorf("the error should name the secret to fix, got %v", err)
	}
}

// The property the compiled Kubernetes plugin carried, and its test with it.
// When the plugin became a module the dialling moved to the host; without this
// the property would have moved nowhere.
func TestClientRefusesCrossOriginRedirect(t *testing.T) {
	elsewhere := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Write([]byte(`{"secret":"this should never be read"}`))
	}))
	defer elsewhere.Close()

	api := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, elsewhere.URL+"/anything", http.StatusFound)
	}))
	defer api.Close()

	c, err := Client("k8s", 5*time.Second, "")
	if err != nil {
		t.Fatal(err)
	}
	resp, err := c.Get(api.URL + "/api/v1/namespaces")
	if err == nil {
		resp.Body.Close()
		t.Fatal("the redirect was followed off the origin the plugin was pointed at")
	}
	if !strings.Contains(err.Error(), "refusing redirect") {
		t.Fatalf("error = %v", err)
	}
}

// An ordinary redirect inside the same origin is not the thing being stopped —
// an API server that adds a trailing slash must keep working.
func TestClientFollowsRedirectWithinTheOrigin(t *testing.T) {
	var hits int
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits++
		if r.URL.Path == "/a" {
			http.Redirect(w, r, "/b", http.StatusFound)
			return
		}
		w.Write([]byte(`ok`))
	}))
	defer srv.Close()

	c, err := Client("k8s", 5*time.Second, "")
	if err != nil {
		t.Fatal(err)
	}
	resp, err := c.Get(srv.URL + "/a")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 || hits != 2 {
		t.Fatalf("status %d after %d requests — an in-origin redirect has to be followed", resp.StatusCode, hits)
	}
}

// In a sandbox the proxy from the environment is the way out, for a system with
// its own CA as for any other (#1006). Go reads those variables once per
// process, so the request is made in a child that starts with them.
func TestClientWithCAGoesThroughTheProxy(t *testing.T) {
	const childVar = "TRUST_TEST_CA"
	if ca := os.Getenv(childVar); ca != "" {
		c, err := Client("demo", 5*time.Second, ca)
		if err != nil {
			t.Fatal(err)
		}
		if resp, err := c.Get("https://api.example.invalid/version"); err == nil {
			resp.Body.Close()
		}
		return
	}
	asked := make(chan string, 1)
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case asked <- r.Method + " " + r.Host:
		default:
		}
		w.WriteHeader(http.StatusForbidden)
	}))
	defer proxy.Close()

	child := exec.Command(os.Args[0], "-test.run=^TestClientWithCAGoesThroughTheProxy$") // #nosec G204 — this test binary itself
	child.Env = append(os.Environ(), childVar+"="+selfSigned(t),
		"HTTPS_PROXY="+proxy.URL, "https_proxy="+proxy.URL, "NO_PROXY=", "no_proxy=")
	if out, err := child.CombinedOutput(); err != nil {
		t.Fatalf("child: %v\n%s", err, out)
	}
	select {
	case got := <-asked:
		if got != "CONNECT api.example.invalid:443" {
			t.Errorf("the proxy was asked for %q", got)
		}
	default:
		t.Error("the request went past the proxy")
	}
}

// A CA says who is trusted, not where a request may go.
func TestClientWithCAKeepsTheRefusedDestinations(t *testing.T) {
	srv := httptest.NewTLSServer(http.NotFoundHandler())
	defer srv.Close()
	ca := string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: srv.Certificate().Raw}))
	c, err := Client("demo", 5*time.Second, ca)
	if err != nil {
		t.Fatal(err)
	}
	req, err := http.NewRequestWithContext(netguard.Guard(context.Background()), http.MethodGet, srv.URL, nil)
	if err != nil {
		t.Fatal(err)
	}
	if resp, err := c.Do(req); err == nil {
		resp.Body.Close()
		t.Fatal("a guarded request reached loopback")
	}
}
