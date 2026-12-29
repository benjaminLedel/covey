package settings

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"fmt"
	"regexp"
)

// The applications people sign in to covey through (#1017). A provider whose
// configuration is incomplete is not offered. Kept apart from connect.*: that
// one lets agents into an account, this one only says who somebody is.
const (
	SigninGoogleID = "signin.google_client_id"
	// #nosec G101 — the key the secret is stored under, not the secret.
	SigninGoogleSecret = "signin.google_client_secret"
	// SigninAppleID is the Services ID, not the App ID.
	SigninAppleID   = "signin.apple_services_id"
	SigninAppleTeam = "signin.apple_team_id"
	SigninAppleKey  = "signin.apple_key_id"
	// SigninApplePrivateKey is the .p8 file Apple hands out once.
	SigninApplePrivateKey = "signin.apple_private_key"
)

func init() {
	for _, k := range []string{SigninGoogleID, SigninGoogleSecret, SigninAppleID, SigninAppleTeam, SigninAppleKey, SigninApplePrivateKey} {
		Defaults[k] = ""
	}
	Secrets[SigninGoogleSecret] = true
	Secrets[SigninApplePrivateKey] = true
}

var appleIDRe = regexp.MustCompile(`^[A-Z0-9]{10}$`)

func validateSignin(key, value string) error {
	if value == "" {
		return nil
	}
	switch key {
	case SigninGoogleID, SigninAppleID:
		if !clientIDRe.MatchString(value) {
			return fmt.Errorf("%w: %s must be the ID as the provider shows it", ErrInvalid, key)
		}
	case SigninGoogleSecret:
		if !visibleRe.MatchString(value) {
			return fmt.Errorf("%w: %s must be the client secret as the provider shows it", ErrInvalid, key)
		}
	case SigninAppleTeam, SigninAppleKey:
		if !appleIDRe.MatchString(value) {
			return fmt.Errorf("%w: %s must be the ten characters Apple shows", ErrInvalid, key)
		}
	case SigninApplePrivateKey:
		if _, err := ParseAppleKey(value); err != nil {
			return fmt.Errorf("%w: %s must be the content of the .p8 file from Apple", ErrInvalid, key)
		}
	}
	return nil
}

// ParseAppleKey reads the .p8 file: a P-256 key in PKCS #8.
func ParseAppleKey(value string) (*ecdsa.PrivateKey, error) {
	block, _ := pem.Decode([]byte(value))
	if block == nil {
		return nil, errors.New("no PEM block")
	}
	k, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, err
	}
	key, ok := k.(*ecdsa.PrivateKey)
	if !ok || key.Curve != elliptic.P256() {
		return nil, errors.New("not a P-256 key")
	}
	return key, nil
}

// SigninClient is the application for one provider. Team, Key and PrivateKey
// are Apple's, Secret is Google's.
type SigninClient struct {
	ID, Secret            string
	Team, Key, PrivateKey string
}

// SigninFor reads the application for a provider; ok is false where it is
// unknown or its configuration is incomplete.
func (s *Store) SigninFor(ctx context.Context, provider string) (c SigninClient, ok bool, err error) {
	plain := func(key string) (v string) {
		if err == nil {
			v, err = s.Get(ctx, key)
		}
		return v
	}
	sealed := func(key string) (v string) {
		if err == nil {
			v, err = s.GetSecret(ctx, key)
		}
		return v
	}
	switch provider {
	case "google":
		if c.ID = plain(SigninGoogleID); c.ID != "" {
			c.Secret = sealed(SigninGoogleSecret)
		}
		return c, err == nil && c.ID != "" && c.Secret != "", err
	case "apple":
		if c.ID = plain(SigninAppleID); c.ID != "" {
			c.Team, c.Key, c.PrivateKey = plain(SigninAppleTeam), plain(SigninAppleKey), sealed(SigninApplePrivateKey)
		}
		return c, err == nil && c.ID != "" && c.Team != "" && c.Key != "" && c.PrivateKey != "", err
	}
	return c, false, nil
}
