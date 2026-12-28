package settings

import (
	"context"
	"fmt"
	"regexp"
)

// The applications the operator registered with Google and Microsoft, through
// which people connect their own accounts (#985). Without one the provider is
// not offered.
const (
	ConnectGoogleID = "connect.google_client_id"
	// #nosec G101 — the key the secret is stored under, not the secret.
	ConnectGoogleSecret = "connect.google_client_secret"
	ConnectMicrosoftID  = "connect.microsoft_client_id"
	// #nosec G101 — the key the secret is stored under, not the secret.
	ConnectMicrosoftSecret = "connect.microsoft_client_secret"
	// ConnectMicrosoftTenant narrows who can sign in: common (everybody),
	// organizations, consumers, or one tenant.
	ConnectMicrosoftTenant = "connect.microsoft_tenant"
)

func init() {
	for _, k := range []string{ConnectGoogleID, ConnectGoogleSecret, ConnectMicrosoftID, ConnectMicrosoftSecret} {
		Defaults[k] = ""
	}
	Defaults[ConnectMicrosoftTenant] = "common"
	Secrets[ConnectGoogleSecret] = true
	Secrets[ConnectMicrosoftSecret] = true
}

var (
	clientIDRe = regexp.MustCompile(`^[A-Za-z0-9._-]{8,200}$`)
	tenantRe   = regexp.MustCompile(`^[A-Za-z0-9.-]{3,100}$`)
	visibleRe  = regexp.MustCompile(`^[!-~]{8,500}$`)
)

func validateConnect(key, value string) error {
	switch key {
	case ConnectGoogleID, ConnectMicrosoftID:
		if value != "" && !clientIDRe.MatchString(value) {
			return fmt.Errorf("%w: %s must be the client ID as the provider shows it", ErrInvalid, key)
		}
	case ConnectGoogleSecret, ConnectMicrosoftSecret:
		if value != "" && !visibleRe.MatchString(value) {
			return fmt.Errorf("%w: %s must be the client secret as the provider shows it", ErrInvalid, key)
		}
	case ConnectMicrosoftTenant:
		if !tenantRe.MatchString(value) {
			return fmt.Errorf("%w: %s must be common, organizations, consumers or the ID of a tenant", ErrInvalid, key)
		}
	}
	return nil
}

// ConnectClient reads the application for a provider.
func (s *Store) ConnectClient(ctx context.Context, provider string) (id, secret, tenant string, err error) {
	idKey, secretKey := ConnectGoogleID, ConnectGoogleSecret
	if provider == "microsoft" {
		idKey, secretKey = ConnectMicrosoftID, ConnectMicrosoftSecret
		if tenant, err = s.Get(ctx, ConnectMicrosoftTenant); err != nil {
			return "", "", "", err
		}
	}
	if id, err = s.Get(ctx, idKey); err != nil || id == "" {
		return "", "", "", err
	}
	secret, err = s.GetSecret(ctx, secretKey)
	return id, secret, tenant, err
}
