package httpapi

import (
	"errors"
	"net/http"

	"covey/internal/access"
	"covey/internal/identity"
	"covey/internal/wallet"
)

/* The wallet of an agent (#983): what it may spend, where, and what it spent.
   Setting one up hands out money, so in an organisation that is for its
   administrators; whoever has a workspace of their own is that there. */

func walletRule() accessRule {
	return levelOr(access.Own, []string{identity.RoleOrgAdmin, identity.RoleSecurity, identity.RoleControlling, identity.RoleAuditor}, access.Meta)
}

func walletChangeRule() accessRule {
	return rolesOnly([]string{identity.RoleOrgAdmin}, false)
}

type walletAnswer struct {
	// Provider is empty where the instance cannot issue cards; then there is
	// nothing to set up.
	Provider string `json:"provider"`
	// Trial: the cards pay nowhere.
	Trial     bool              `json:"trial,omitempty"`
	MayChange bool              `json:"may_change"`
	Wallet    *wallet.Wallet    `json:"wallet"`
	Used      int64             `json:"used"`
	Purchases []wallet.Purchase `json:"purchases"`
}

func (s *Server) handleGetWallet(w http.ResponseWriter, r *http.Request) {
	agent := agentFrom(r)
	a := walletAnswer{Purchases: []wallet.Purchase{}}
	if s.Wallets == nil || s.Wallets.Provider == nil {
		writeJSON(w, http.StatusOK, a)
		return
	}
	a.Provider = s.Wallets.Provider.Name()
	a.Trial = a.Provider == "trial"
	a.MayChange = principalFrom(r).Role == identity.RoleOrgAdmin
	have, err := s.Wallets.Get(r.Context(), agent.ID)
	switch {
	case errors.Is(err, wallet.ErrNone):
	case err != nil:
		mapErr(w, err)
		return
	default:
		a.Wallet = &have
		if a.Used, err = s.Wallets.Used(r.Context(), agent.ID, have.Currency); err != nil {
			mapErr(w, err)
			return
		}
	}
	list, err := s.Wallets.List(r.Context(), agent.ID, 50)
	if err != nil {
		mapErr(w, err)
		return
	}
	if list != nil {
		a.Purchases = list
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, a)
}

func (s *Server) handlePutWallet(w http.ResponseWriter, r *http.Request) {
	agent, p := agentFrom(r), principalFrom(r)
	if s.Wallets == nil || s.Wallets.Provider == nil {
		writeErr(w, http.StatusConflict, "this instance has no card provider (COVEY_CARD_PROVIDER)")
		return
	}
	var in struct {
		wallet.Wallet
		// Ask missing is a yes: not to be asked has to be said.
		Ask *bool `json:"ask"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid wallet")
		return
	}
	in.Wallet.Ask = in.Ask == nil || *in.Ask
	have, err := in.Wallet.Clean()
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Wallets.Put(r.Context(), agent.OrgID, agent.ID, &p.ID, have); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, have)
}

func (s *Server) handleDeleteWallet(w http.ResponseWriter, r *http.Request) {
	if s.Wallets != nil {
		if err := s.Wallets.Remove(r.Context(), agentFrom(r).ID); err != nil {
			mapErr(w, err)
			return
		}
	}
	w.WriteHeader(http.StatusNoContent)
}
