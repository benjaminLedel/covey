package httpapi

import (
	"context"
	"errors"
	"net"
	"net/http"
	"slices"
	"strconv"
	"strings"

	"covey/internal/accounts"
	"covey/internal/identity"
	"covey/internal/sso"
)

// AuthMode's zero value retains the per-organisation sign-in flow.
type AuthMode struct {
	domain   string
	recovery string
}

func ParseAuthMode(mode, domain, recovery string, policy *sso.LoginPolicy) (AuthMode, error) {
	if (mode == "" || mode == "default") && domain == "" && recovery == "" {
		return AuthMode{}, nil
	}
	if mode != "sso_only" || domain == "" || sso.NormalizeDomain(domain) != domain || (policy != nil && !slices.Contains(policy.Domains, domain)) {
		return AuthMode{}, errors.New("expected COVEY_AUTH_MODE=sso_only with a verified COVEY_SSO_DEFAULT_DOMAIN allowed by the login policy")
	}
	if recovery != "" {
		host, port, err := net.SplitHostPort(recovery)
		n, e := strconv.ParseUint(port, 10, 16)
		if err != nil || host != "127.0.0.1" || e != nil || n == 0 || policy == nil || len(policy.LocalOnly) == 0 {
			return AuthMode{}, errors.New("COVEY_RECOVERY_LISTEN_ADDR requires 127.0.0.1:<port> and local_only in COVEY_SSO_LOGIN_POLICY")
		}
	}
	return AuthMode{domain, recovery}, nil
}

type recoveryKey struct{}

// ListenRecovery binds a separate socket. Never infer recovery from the
// peer address, Host or forwarding headers of the public listener.
func (m AuthMode) ListenRecovery() (net.Listener, error) {
	if m.recovery == "" {
		return nil, nil
	}
	return net.Listen("tcp4", m.recovery)
}

func RecoveryHandler(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), recoveryKey{}, true)))
	})
}

func recoveryRequest(r *http.Request) bool { return r.Context().Value(recoveryKey{}) == true }

func (s *Server) recoveryEmail(email string) bool {
	return s.SSO != nil && s.SSO.LoginPolicy != nil && slices.Contains(s.SSO.LoginPolicy.LocalOnly, strings.ToLower(strings.TrimSpace(email)))
}

func (s *Server) permittedPrincipal(r *http.Request, p identity.Principal) bool {
	if s.AuthMode.domain == "" {
		return true
	}
	admin := p.PlatformRole == accounts.RoleSystemAdmin
	reserved := s.recoveryEmail(p.Email)
	if recoveryRequest(r) {
		return s.AuthMode.recovery != "" && admin && reserved
	}
	return !admin && !reserved
}

func (s *Server) localRegistration(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if s.AuthMode.domain != "" {
			writeSSORequired(w)
			return
		}
		next(w, r)
	}
}

// Validate the routing domain against the database, without contacting the IdP.
func (s *Server) CheckSignIn(ctx context.Context) error {
	if s.AuthMode.domain == "" {
		return nil
	}
	route, ok, err := s.SSO.DiscoverDomain(ctx, s.AuthMode.domain)
	if err != nil {
		return err
	}
	if !ok || !route.Required {
		return errors.New("COVEY_SSO_DEFAULT_DOMAIN must be verified with mandatory SSO")
	}
	return nil
}
