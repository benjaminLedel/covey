package secrets

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1" // #nosec G505 -- RFC 6238 as the sites speak it, not a signature
	"encoding/base32"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net/url"
	"strings"
	"time"
)

/* Logins (#961): a name and a password an agent signs in with, bound to one
   site. They are an agent's own secret under a key of their own, so they share
   the encryption and go with the agent. The key is out of reach of a
   {{secret:…}} placeholder: only browser/login gets at the value, and only for
   the page that is open. */

const loginPrefix = "login:"

// LoginWait is the correlation key of a task that waits for somebody to store
// a login, followed by the site.
const LoginWait = "covey:login:"

// Login is what is stored for one site. The JSON names are the stored form.
type Login struct {
	Username string `json:"username"`
	Password string `json:"password"`
	// CodeKey is the key one-time codes are made from (base32), empty when the
	// site asks for none.
	CodeKey string `json:"code_key,omitempty"`
	// Own: covey made the password up when the agent opened the account (#993).
	// Nobody else knows it.
	Own bool `json:"own,omitempty"`
}

// NewPassword makes up a password for an account an agent opens. It has what
// sites usually ask for: small and capital letters, a digit and a sign.
func NewPassword() string {
	const small, large, digits = "abcdefghijkmnpqrstuvwxyz", "ABCDEFGHJKLMNPQRSTUVWXYZ", "23456789"
	pick := func(from string) byte {
		n, _ := rand.Int(rand.Reader, big.NewInt(int64(len(from)))) // never fails, see crypto/rand
		return from[n.Int64()]
	}
	out := make([]byte, 20)
	for i := range out {
		switch {
		case i == 6 || i == 13:
			out[i] = '-'
		case i%7 == 0:
			out[i] = pick(large)
		case i%7 == 1:
			out[i] = pick(digits)
		default:
			out[i] = pick(small + large + digits)
		}
	}
	return string(out)
}

// IsLogin says whether a key holds a login.
func IsLogin(key string) bool { return strings.HasPrefix(key, loginPrefix) }

// LoginKey is the key the login for a site is stored under.
func LoginKey(site string) string { return loginPrefix + site }

// LoginSite is the site of a login's key.
func LoginSite(key string) string { return strings.TrimPrefix(key, loginPrefix) }

// CleanSite reads a site as a person or a browser writes it: a host, with a
// port where it is not the usual one. An address may be given in full; it has
// to be https.
func CleanSite(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if !strings.Contains(raw, "://") {
		raw = "https://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" || u.User != nil || strings.ContainsAny(u.Host, " \t\"'<>\\") {
		return "", errors.New("that is no address of a site")
	}
	if !strings.EqualFold(u.Scheme, "https") {
		return "", errors.New("a login is kept for https sites only")
	}
	host := strings.TrimSuffix(strings.ToLower(u.Hostname()), ".")
	if host == "" || len(host) > 253 {
		return "", errors.New("that is no address of a site")
	}
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	if p := u.Port(); p != "" && p != "443" {
		host += ":" + p
	}
	return host, nil
}

// Seal is the stored form.
func (l Login) Seal() (string, error) {
	b, err := json.Marshal(l)
	return string(b), err
}

// OpenLogin reads the stored form. The error never carries the value.
func OpenLogin(v string) (Login, error) {
	var l Login
	if err := json.Unmarshal([]byte(v), &l); err != nil {
		return Login{}, errors.New("the stored login is unreadable")
	}
	return l, nil
}

// CleanCodeKey reads the key for one-time codes as sites show it: in groups,
// in small letters, or as the otpauth:// address behind the picture.
func CleanCodeKey(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "", nil
	}
	if strings.HasPrefix(strings.ToLower(raw), "otpauth://") {
		u, err := url.Parse(raw)
		if err != nil || !strings.EqualFold(u.Host, "totp") {
			return "", errors.New("that is no key for one-time codes")
		}
		q := u.Query()
		if a := q.Get("algorithm"); a != "" && !strings.EqualFold(a, "SHA1") ||
			q.Get("digits") != "" && q.Get("digits") != "6" || q.Get("period") != "" && q.Get("period") != "30" {
			return "", errors.New("this kind of one-time code is not supported")
		}
		raw = q.Get("secret")
	}
	key := strings.TrimRight(strings.ToUpper(strings.NewReplacer(" ", "", "-", "").Replace(raw)), "=")
	if b, err := codeKey(key); err != nil || len(b) < 10 {
		return "", errors.New("that is no key for one-time codes")
	}
	return key, nil
}

func codeKey(key string) ([]byte, error) {
	return base32.StdEncoding.WithPadding(base32.NoPadding).DecodeString(key)
}

// Code is the one-time code at a moment (RFC 6238: SHA-1, 30 seconds, six
// digits, which is what sites use).
func (l Login) Code(at time.Time) (string, error) {
	key, err := codeKey(l.CodeKey)
	if err != nil || len(key) == 0 {
		return "", errors.New("no key for one-time codes is stored")
	}
	var msg [8]byte
	binary.BigEndian.PutUint64(msg[:], uint64(at.Unix()/30)) // #nosec G115 -- a time after 1970
	mac := hmac.New(sha1.New, key)
	mac.Write(msg[:])
	sum := mac.Sum(nil)
	off := sum[len(sum)-1] & 0x0f
	n := binary.BigEndian.Uint32(sum[off:off+4]) & 0x7fffffff
	return fmt.Sprintf("%06d", n%1_000_000), nil
}
