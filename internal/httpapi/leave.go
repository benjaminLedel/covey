package httpapi

import (
	"net/http"
	"time"

	"github.com/google/uuid"

	"covey/internal/identity"
)

// handleDeleteOwnAccount — POST /me/account/delete {"password": …} (#1001):
// the person's own login, with the personal workspace and all that is in it.
//
// An app that can create an account has to be able to delete it, so an API key
// may do this; what proves the person is the password, under the limit the
// sign-in has. Whoever has a seat in an organisation is that organisation's
// member, and leaves it through its administrator first.
func (s *Server) handleDeleteOwnAccount(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Password string `json:"password"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	now, key := time.Now(), s.loginKey(r, p.Email)
	if s.loginLimiter.blocked(key, now) {
		writeErr(w, http.StatusTooManyRequests, "too many failed attempts — please try again later")
		return
	}
	if ok, err := s.freshWithoutPassword(r, p); err != nil {
		mapErr(w, err)
		return
	} else if !ok {
		// The password, or for an account without one a sign-in just now.
		if in.Password == "" {
			writeErr(w, http.StatusForbidden, "enter your password; without one, sign out, sign in again and delete the account within ten minutes")
			return
		}
		who, err := s.Identity.AuthenticateHuman(r.Context(), identity.Credentials{Email: p.Email, Password: in.Password})
		if err != nil || who.AccountID != p.AccountID {
			s.loginLimiter.fail(key, now)
			writeErr(w, http.StatusForbidden, "the password is not correct")
			return
		}
		s.loginLimiter.reset(key)
	}

	// Before anything is taken back outside: may it be deleted at all.
	if err := s.Org.MayLeave(r.Context(), p.AccountID); err != nil {
		mapErr(w, err)
		return
	}
	s.takeBackOutside(r, p.AccountID)
	if err := s.Org.DeleteAccount(r.Context(), p.AccountID); err != nil {
		mapErr(w, err)
		return
	}
	s.Log.Info("account deleted by its owner", "account", p.AccountID)
	s.setSessionCookie(w, "", -1)
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// freshWithoutPassword: the account has no password, since it came through a
// provider (#1017), and this session began a moment ago. The sign-in then
// stands for the password. So does the one the app's key came of (#1019); any
// other key is no sign-in.
func (s *Server) freshWithoutPassword(r *http.Request, p identity.Principal) (bool, error) {
	if s.Signin == nil {
		return false, nil
	}
	has, err := s.Signin.HasPassword(r.Context(), p.AccountID)
	if err != nil || has {
		return false, err
	}
	var fresh bool
	if p.ViaAPIKey {
		// The keys for the further organisations were made in the same moment.
		err = s.Pool.QueryRow(r.Context(), `SELECT EXISTS (SELECT 1 FROM device_pairings d
			JOIN api_keys k ON k.account_id=d.account_id AND k.created_at=d.redeemed_at
			WHERE k.id=$1 AND d.challenge<>'' AND d.redeemed_at > now() - interval '10 minutes')`, p.KeyID).Scan(&fresh)
		return fresh, err
	}
	err = s.Pool.QueryRow(r.Context(), `SELECT EXISTS (SELECT 1 FROM http_sessions
		WHERE token_hash=$1 AND account_id=$2 AND created_at > now() - interval '10 minutes')`,
		s.currentSessionHash(r), p.AccountID).Scan(&fresh)
	return fresh, err
}

// takeBackOutside ends what covey holds for the account elsewhere, while the
// credentials to do so are still there: mailboxes and other accesses it created
// for the agents, and the connected Google and Microsoft accounts. A service
// that does not answer keeps nobody's account alive.
func (s *Server) takeBackOutside(r *http.Request, accountID uuid.UUID) {
	ctx := r.Context()
	rows, err := s.Pool.Query(ctx, `SELECT a.id FROM agents a JOIN organizations o ON o.id=a.org_id
		WHERE o.personal_account_id=$1`, accountID)
	var ids []uuid.UUID
	for err == nil && rows.Next() {
		var id uuid.UUID
		if err = rows.Scan(&id); err == nil {
			ids = append(ids, id)
		}
	}
	if rows != nil {
		rows.Close()
	}
	if err != nil {
		s.Log.Warn("agents of a leaving account not read", "account", accountID, "err", err)
	}
	for _, id := range ids {
		if a, err := s.Registry.Get(ctx, id); err == nil && s.Orch != nil {
			s.Orch.DeprovisionAccess(ctx, a)
		}
	}
	if s.Signin != nil {
		if err := s.Signin.Revoke(ctx, accountID); err != nil {
			s.Log.Warn("sign-in of a leaving account not revoked", "account", accountID, "err", err)
		}
	}
	if s.Connect == nil {
		return
	}
	list, err := s.Connect.List(ctx, accountID)
	if err != nil {
		s.Log.Warn("connections of a leaving account not read", "account", accountID, "err", err)
	}
	for _, c := range list {
		if _, err := s.Connect.Disconnect(ctx, accountID, c.Provider); err != nil {
			s.Log.Warn("connection of a leaving account not ended", "provider", c.Provider, "err", err)
		}
	}
}
