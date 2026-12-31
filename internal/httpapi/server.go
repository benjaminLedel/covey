// Package httpapi is the API/BFF part of the binary (spec/10): REST API with
// RBAC, daemon WebSocket, SSE live updates, Zammad webhook and the embedded
// admin SPA.
package httpapi

import (
	"context"
	"covey/internal/claudeapi"
	"covey/internal/signin"
	"covey/internal/sso"
	"covey/internal/teamsapp"
	"covey/internal/teamsuser"
	"covey/internal/workspace"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io/fs"
	"log/slog"
	"net/http"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"covey/internal/access"
	"covey/internal/accounts"
	"covey/internal/agents"
	"covey/internal/audit"
	"covey/internal/backlog"
	"covey/internal/buildinfo"
	"covey/internal/chat"
	"covey/internal/config"
	"covey/internal/connect"
	"covey/internal/details"
	"covey/internal/dream"
	"covey/internal/egress"
	"covey/internal/githubapp"
	"covey/internal/guardrails"
	"covey/internal/homestore"
	"covey/internal/identity"
	"covey/internal/llm"
	"covey/internal/mail"
	"covey/internal/mailbox"
	"covey/internal/marketplace"
	"covey/internal/mediastore"
	"covey/internal/memory"
	"covey/internal/messenger"
	"covey/internal/notice"
	"covey/internal/notify"
	"covey/internal/observability"
	"covey/internal/orchestrator"
	"covey/internal/org"
	"covey/internal/orgrepo"
	"covey/internal/push"
	reqlogstore "covey/internal/reqlog/store"
	"covey/internal/runner"
	runnerstore "covey/internal/runner/store"
	"covey/internal/runtimes"
	"covey/internal/sandbox"
	"covey/internal/sandboxfs"
	"covey/internal/secrets"
	"covey/internal/settings"
	"covey/internal/skills"
	"covey/internal/speech"
	targetstore "covey/internal/target/store"
	"covey/internal/templates"
	"covey/internal/voice"
	"covey/internal/waitlist"
	"covey/internal/wallet"
	"covey/internal/workflowhost"
	"covey/internal/workplaces"
)

type Server struct {
	Pool *pgxpool.Pool
	// Access computes what a seat may do with an agent (FR-004); nil = built
	// from Pool on first use.
	Access   *access.Store
	Registry *agents.Registry
	Backlog  *backlog.Store
	/* Das Gespräch. Es liegt neben dem Backlog und nicht darin: Der Backlog
	   ist das Hauptbuch, das Gespräch der Umschlag (internal/chat). */
	Chat *chat.Store
	/* OrgLLM, when set, replaces how the control plane finds an
	   organisation's model (resolveOrgLLM). For tests, which have no
	   credential and want to see what the triage and the narration (#411)
	   do with an answer; nil in production. */
	OrgLLM func(ctx context.Context, orgID uuid.UUID) (llm.Provider, error)
	// CallGreetingTimeout bounds the model's turn for a call's greeting
	// (#513); zero is callgreeting.Timeout. Set shorter only by tests.
	CallGreetingTimeout time.Duration
	// Media holds a person's media — the pictures in notes (#344). Nil means
	// the builtin Postgres store. Not Blobs, the home store below.
	Media mediastore.Store
	// Push is how this instance sends notifications, as its settings say
	// (#379, #431): the platform page reads and changes it, and the relay
	// route delivers for other instances when it sends directly and was told
	// to relay. Nil: the relay route answers 404 and the page 503.
	Push *push.Provider
	// Speech is the models the app recognises speech with (#348,
	// #351, speech.go). Nil: speech is off on this instance.
	Speech  *speech.Set
	Obs     *observability.Store
	Rails   *guardrails.Store
	Secrets secrets.Store
	Details *details.Store
	// Connect holds the accounts people connected (#985); nil: not offered.
	Connect *connect.Store
	Wallets *wallet.Store
	// Mailboxes are the agents' mail addresses (#984).
	Mailboxes *mailbox.Store
	// Notices is what agents look at by themselves (#986).
	Notices  *notice.Store
	Runtimes *runtimes.Store
	Identity identity.Provider
	Memory   *memory.Store
	Dreams   *dream.Store
	Org      *org.Store
	Targets  *targetstore.Store
	// Marketplace is the plugin catalogue the store offers installs from
	// (spec/22). nil / empty URL = no catalogue configured.
	Marketplace *marketplace.Client
	// Workplaces is the published workplace catalogue (spec/16) — which image
	// belongs to which covey version. nil = none configured; then the
	// compiled defaults and the environment stand.
	Workplaces *sandbox.Source
	// OrgWorkplaces are the workplaces an organisation brought along itself —
	// an image of its own under a name of its own (spec/16).
	OrgWorkplaces *workplaces.Store
	// Settings are the instance's own switches (internal/settings).
	// nil = the defaults apply, which for signup.mode means: closed.
	Settings *settings.Store
	// Accounts and Waitlist carry self-registration (FR-002). nil = the public
	// sign-up endpoints answer 404 — an instance that cannot register anybody
	// does not advertise the attempt.
	Accounts *accounts.Store
	Waitlist *waitlist.Store
	// Mail is how the installation sends a message of its own — the test
	// mail, and from #168 onwards the verification and reset links. nil = the
	// instance cannot send, which every caller has to handle: registration
	// refuses rather than creating an account nobody can confirm.
	Mail mail.Sender
	// gesehenZuletzt remembers, per process, when a seat was last written to
	// humans.last_seen_at — the in-process half of the presence throttle
	// (#315). Not configuration and not state anybody may read: a cache whose
	// loss costs one extra statement.
	gesehenZuletzt sync.Map
	// followupTried is when a message was last given to the turn that writes
	// suggestions (followup.go), by its id; gone once it worked.
	followupTried sync.Map
	// Notify records what a person should be told about by mail (#169).
	// nil = the installation keeps its news to itself; the preference
	// endpoints then answer with an empty set instead of failing.
	Notify *notify.Store
	// Skills are the agents' capabilities (library + agent-owned).
	// nil = feature switched off; the skill routes then answer with 503
	// (the same meaning as orchestrator.Options.Skills == nil).
	Skills *skills.Store
	// SkillFetcher downloads skill archives for the URL import. The zero
	// value refuses non-public addresses; tests hand in a client that may
	// reach their local server.
	SkillFetcher skills.Fetcher
	// Workflows runs the organisation's workflows (#563, #564). nil = the
	// workflow routes answer 503.
	Workflows *workflowhost.Host
	// Voices is the organisation's style library (spec/24). nil = the feature
	// is not configured on this instance, and the API says so rather than
	// panicking.
	Voices *voice.Store
	Orch   *orchestrator.Orchestrator
	WebFS  fs.FS // dist of the SPA; nil = API only
	Log    *slog.Logger

	// Egress (UI-managed). EgressStore is always set; EgressEnforced mirrors
	// the process config, EgressDefaults are the ENV additions from
	// COVEY_EGRESS_ALLOW (changeable only via config). The functional base
	// allowlist sits configurably in the DB (egress_default_hosts). The proxy
	// reloads changes by itself (resolver cache with TTL).
	EgressStore    *egress.Store
	EgressEnforced bool
	EgressDefaults []string

	// Config is the process configuration — read by the platform diagnostics,
	// which answer what a restart would run into here (images, store, egress).
	// nil = the question is left unasked rather than answered by guessing.
	Config *config.Config

	// Runners are the execution nodes (spec/16). They authenticate with their
	// own token against /api/runner/v1/… — the only interface they have to the
	// platform. nil = the runner API answers 503 (tests).
	Runners *runnerstore.Store
	// RunnerPool is the control plane's side of the protocol: a foreign runner
	// that connects is taken into it. nil = only the built-in one (tests).
	RunnerPool *runner.Pool
	// RunnerDownloadBase is where a runner fetches its new binary from when it
	// is told to update itself. Empty = the releases of the public repository,
	// which is where install.sh gets it too. Set for an installation that does
	// not reach GitHub, or that publishes its own builds.
	RunnerDownloadBase string
	// Blobs is the home store. A remote runner reaches its blocks through the
	// runner API — it never gets the store's credentials (spec/16).
	Blobs homestore.BlobStore
	// storeSizes caches the store's fill level per organisation — walking the
	// block directory is a disk pass, and the dashboard asks on every visit.
	storeSizes storeSizeCache

	Templates *templates.Store

	// Audit records the administrative actions of humans (internal/audit).
	// nil = no audit (tests); the middleware then stays silent.
	Audit *audit.Store

	// ReqLog logs the HTTP requests at the edges (webhooks in, target-system
	// calls out). nil = switched off (COVEY_REQUEST_LOG=false).
	ReqLog *reqlogstore.Store

	// DataPlane answers whether a sandbox could be started at all — the first
	// steps read it so that a setup which cannot run anything says so on the
	// agent overview instead of in the recording of a task that never ran.
	// nil = the provider cannot say (tests, future providers); the question is
	// then left unasked rather than answered by guessing.
	DataPlane orchestrator.DataPlaneChecker
	dataPlane cachedCheck

	// WebhookSecrets: target-system name → signature secret
	// (ENV COVEY_<SYSTEM>_WEBHOOK_SECRET, e.g. COVEY_ZAMMAD_WEBHOOK_SECRET).
	WebhookSecrets map[string]string
	// UnsignedWebhooks: systems whose webhooks pass without any secret, by the
	// operator's explicit choice (COVEY_UNSIGNED_WEBHOOKS). See webhookSecret.
	UnsignedWebhooks map[string]bool
	// TeamsApp is the installation's own Teams app (#710); nil = none.
	TeamsApp *teamsapp.Service
	// Messengers takes people's messages from Telegram and the like (#987);
	// nil = none.
	Messengers *messenger.Service
	// TeamsUser is "Teams as a person" (#712); nil = not offered.
	TeamsUser *teamsuser.Service
	// GitHubApp connects organisations to GitHub through a GitHub App (the
	// platform's shared one or their own). nil = not offered.
	GitHubApp *githubapp.Service
	// Workspaces are the personal workspaces (#948); nil = there are none.
	Workspaces *workspace.Store
	// SSO is single sign-on per organisation (#723); nil = not offered.
	SSO *sso.Service
	// Signin is signing in with Apple and Google (#1017); nil = not offered.
	Signin     *signin.Service
	AuthMode   AuthMode
	SessionTTL time.Duration
	// SiteURL is this instance's externally reachable address: canonical and
	// sitemap.xml of the website, the webhook and trigger URLs to copy, the
	// target URL in the downloadable skill. Empty = derive it from the request
	// (origin() in seo.go), which suffices behind a clean reverse proxy.
	//
	// cfg.PublicURL deliberately does NOT belong here: that is the address over
	// which sandboxes reach the control plane — with the docker provider mostly
	// a loopback. Showing it in an HTTP response would always be wrong, and as
	// long as the server does not even know it, that cannot happen.
	SiteURL string
	// CookieSecure sets the Secure flag on the session cookie (HTTPS only).
	CookieSecure bool
	// HSTS is how far the HTTPS promise reaches: "basic" for this host,
	// "subdomains" for everything below it, "off" for none at all. Empty =
	// basic.
	//
	// It used to be "subdomains", always, and that is a promise about a domain
	// that is not ours (#132). An organisation running covey at
	// covey.example.com got an unrequested guarantee covering every sibling
	// name under it, remembered by every visitor's browser for a year — and if
	// one of those names is an internal tool still on HTTP, it disappears. The
	// remedy (max-age=0) only reaches browsers that come back.
	//
	// "off" is for the installation whose terminating proxy owns the header:
	// nginx appends rather than replaces, so both used to stand, and a browser
	// takes the FIRST one (RFC 6797 §8.1) — ours, undoing what the proxy had
	// carefully left out.
	HSTS string
	// TrustedProxies are the addresses whose X-Forwarded-For is believed —
	// empty (the default) means: none, the peer address counts. It decides who
	// a rate limit and an audit entry are attributed to (clientIP in
	// ratelimit.go, COVEY_TRUSTED_PROXIES in the config).
	TrustedProxies []netip.Prefix

	// BaseCtx is the server's lifecycle. Background work that is meant to
	// outlive a request (an agent's night run, say) hangs off it instead of
	// context.Background() — otherwise it would keep running after a shutdown
	// without anyone waiting for it or being able to cancel it.
	// nil = no lifecycle known (tests); context.Background() then applies.
	BaseCtx context.Context

	// Repos keeps the repository an organisation is connected to (#982), nil
	// without a master key. RepoFetch reads it.
	Repos     *orgrepo.Store
	RepoFetch orgrepo.Fetcher
	// inside is the API as covey calls it itself, see insideTransport.
	inside http.Handler

	// loginLimiter slows brute force on /auth/login, webhookLimiter the
	// unauthenticated webhook endpoints (both initialized lazily in Handler).
	loginLimiter  *loginLimiter
	signupLimiter *webhookLimiter
	// registerLimiter throttles runner enrolment: an unauthenticated route
	// whose only secret is the token being presented (#163).
	registerLimiter *webhookLimiter
	webhookLimiter  *webhookLimiter
	relayLimiter    *webhookLimiter
	// synthLimiter caps speech synthesis per seat (#497).
	synthLimiter *webhookLimiter
	// voiceLists keeps each organisation's provider voice list (#518).
	voiceLists voiceListCache
	// gesprochen holds a call's spoken replies while they are written (#529).
	gesprochen gesprochenHub

	// routen is the route list from dist/app-routes.json
	// (internal/httpapi/approutes.go): which paths the SPA shell answers and
	// which ones are an honest 404.
	routen appRouten
}

func (s *Server) Handler() http.Handler {
	if s.loginLimiter == nil {
		s.loginLimiter = newLoginLimiter()
	}
	if s.signupLimiter == nil {
		s.signupLimiter = newSignupLimiter()
	}
	if s.registerLimiter == nil {
		s.registerLimiter = newRegisterLimiter()
	}
	if s.relayLimiter == nil {
		s.relayLimiter = newRelayLimiter()
	}
	if s.webhookLimiter == nil {
		s.webhookLimiter = newWebhookLimiter()
	}
	if s.synthLimiter == nil {
		s.synthLimiter = newSynthLimiter()
	}
	s.routen = ladeAppRouten(s.WebFS)
	mux := http.NewServeMux()

	// Health/readiness (without auth).
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		w.Write([]byte("ok"))
	})
	mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, r *http.Request) {
		if err := s.Pool.Ping(r.Context()); err != nil {
			http.Error(w, "db not reachable", http.StatusServiceUnavailable)
			return
		}
		w.Write([]byte("ready"))
	})

	// Provenance of the running binary (version, commit, build time) — the
	// footer of the UI shows it. Signed in, not public: which commit runs on an
	// instance is nobody else's business.
	mux.Handle("GET /api/v1/version", s.auth(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, struct {
			buildinfo.Info
			// ConnectApp: /profile/app hands the app every organisation at once
			// (#897). An app asks before it sends somebody there.
			ConnectApp bool `json:"connect_app"`
		}{buildinfo.Get(), true})
	}))

	// The public website's own question, without a session: does this
	// installation accept registrations (public.go).
	mux.HandleFunc("GET /api/v1/public/signup-state", s.handleSignupState)
	mux.HandleFunc("POST /api/v1/public/signup", s.localRegistration(s.handleSignup))
	mux.HandleFunc("POST /api/v1/public/verify", s.localRegistration(s.handleVerify))
	mux.HandleFunc("POST /api/v1/public/verify/resend", s.localRegistration(s.handleResendVerification))
	mux.HandleFunc("POST /api/v1/public/password-reset", s.localRegistration(s.handlePasswordReset))
	mux.HandleFunc("POST /api/v1/public/password-reset/confirm", s.localRegistration(s.handlePasswordResetConfirm))
	mux.HandleFunc("POST /api/v1/public/invitation", s.handleShowInvitation)
	// Single sign-on per organisation (#723): where an address signs in, and
	// the two browser navigations of the sign-in itself.
	mux.HandleFunc("GET /api/v1/public/sso/discover", s.handleSSODiscover)
	mux.HandleFunc("GET /api/sso/start", s.handleSSOStart)
	mux.HandleFunc("GET /api/sso/callback", s.handleSSOCallback)
	// Signing in with Apple and Google (#1017). Apple answers with a POST.
	mux.HandleFunc("GET /api/signin/{provider}/start", s.handleSigninStart)
	mux.HandleFunc("GET /api/signin/{provider}/callback", s.handleSigninCallback)
	mux.HandleFunc("POST /api/signin/{provider}/callback", s.handleSigninCallback)

	// Auth.
	mux.HandleFunc("POST /api/v1/auth/login", s.handleLogin)
	mux.HandleFunc("POST /api/v1/auth/logout", s.handleLogout)
	mux.Handle("GET /api/v1/auth/me", s.auth(s.handleMe))
	mux.Handle("PATCH /api/v1/auth/me", s.auth(s.handleUpdateMe))
	mux.Handle("PUT /api/v1/auth/me/level", s.auth(s.handleSetLevel))
	mux.Handle("GET /api/v1/auth/me/profile", s.auth(s.handleMyProfile))
	// The profile photo (#377): set and removed by its person, seen by the
	// organisation.
	// One's own computer as a place for one's agents (#885).
	mux.Handle("GET /api/v1/me/details", s.auth(s.handleMyDetails))
	mux.Handle("PUT /api/v1/me/details", s.auth(s.handleSetMyDetails))
	mux.Handle("DELETE /api/v1/me/details/consents/{id}", s.auth(s.handleWithdrawDetails))
	mux.Handle("GET /api/v1/me/connections", s.auth(s.handleMyConnections))
	mux.Handle("POST /api/v1/me/connections/finish", s.auth(s.handleFinishConnection))
	mux.Handle("POST /api/v1/me/connections/{provider}", s.auth(s.handleStartConnection))
	mux.Handle("DELETE /api/v1/me/connections/{provider}", s.auth(s.handleDisconnect))
	mux.Handle("GET /api/v1/me/signins", s.auth(s.handleMySignins))
	mux.Handle("POST /api/v1/me/signins/{provider}", s.auth(s.sessionOnly(s.handleConnectSignin)))
	mux.Handle("DELETE /api/v1/me/signins/{provider}", s.auth(s.sessionOnly(s.handleDisconnectSignin)))
	mux.Handle("GET /api/v1/me/messengers", s.auth(s.handleMyMessengers))
	mux.Handle("POST /api/v1/me/messengers/{channel}", s.auth(s.sessionOnly(s.handleLinkMessenger)))
	mux.Handle("PATCH /api/v1/me/messengers/{channel}", s.auth(s.handleSetMessenger))
	mux.Handle("DELETE /api/v1/me/messengers/{channel}", s.auth(s.handleSetMessenger))
	mux.Handle("PUT /api/v1/me/connections/{provider}/agents/{agent}", s.auth(s.handleShareConnection))
	mux.Handle("DELETE /api/v1/me/connections/{provider}/agents/{agent}", s.auth(s.handleShareConnection))
	mux.Handle("GET /api/v1/me/invitations", s.auth(s.handleMyInvitations))
	mux.Handle("POST /api/v1/me/invitations/accept", s.auth(s.handleAcceptInvitation))
	mux.Handle("DELETE /api/v1/me/invitations/{id}", s.auth(s.handleDeclineInvitation))
	mux.Handle("GET /api/v1/me/workspace", s.auth(s.handleMyWorkspace))
	mux.Handle("POST /api/v1/me/account/delete", s.auth(s.handleDeleteOwnAccount))
	mux.Handle("POST /api/v1/me/workspace/upgrade", s.auth(s.handleRequestUpgrade))
	mux.Handle("GET /api/v1/me/computers", s.auth(s.handleMyComputers))
	mux.Handle("POST /api/v1/me/computers", s.auth(s.handleAddComputer))
	mux.Handle("DELETE /api/v1/me/computers/{id}", s.auth(s.handleRemoveComputer))
	mux.Handle("PUT /api/v1/me/photo", s.auth(s.handleSetPhoto))
	mux.Handle("DELETE /api/v1/me/photo", s.auth(s.handleDeletePhoto))
	mux.Handle("GET /api/v1/humans/{id}/photo", s.auth(s.handleHumanPhoto))
	mux.Handle("GET /api/v1/auth/sessions", s.auth(s.handleListSessions))
	mux.Handle("DELETE /api/v1/auth/sessions", s.auth(s.handleRevokeOtherSessions))
	// The seats of this login and the switch between them (#262). auth, not
	// rbac: a session without an organisation must be able to enter one.
	mux.Handle("GET /api/v1/auth/memberships", s.auth(s.handleMemberships))
	mux.Handle("POST /api/v1/auth/switch-org", s.auth(s.sessionOnly(s.handleSwitchOrg)))
	// The notification switches hang on auth and not on rbac: they belong to
	// the person, and a person without a seat still gets mail (#169).
	mux.Handle("GET /api/v1/auth/notifications", s.auth(s.handleGetNotificationPrefs))
	mux.Handle("PUT /api/v1/auth/notifications", s.auth(s.handleSetNotificationPrefs))
	// API keys: readable with either badge, mintable and revocable only with
	// the session — see sessionOnly.
	mux.Handle("GET /api/v1/auth/api-keys", s.auth(s.handleListAPIKeys))
	mux.Handle("POST /api/v1/auth/api-keys", s.auth(s.sessionOnly(s.handleCreateAPIKey)))
	mux.Handle("DELETE /api/v1/auth/api-keys/{id}", s.auth(s.sessionOnly(s.handleDeleteAPIKey)))
	mux.Handle("POST /api/v1/auth/api-keys/{id}/rotate", s.auth(s.sessionOnly(s.handleRotateAPIKey)))
	// Pairing the mobile app (#330, pairing.go): the code is minted with the
	// session like a key, read back while the page waits, and redeemed by the
	// app without a badge — the code is the badge.
	mux.Handle("POST /api/v1/auth/pairings", s.auth(s.sessionOnly(s.handleCreatePairing)))
	mux.Handle("GET /api/v1/auth/pairings/{id}", s.auth(s.handlePairingState))
	mux.HandleFunc("POST /api/v1/auth/pair", s.handleRedeemPairing)
	// The notetaker (#336, notes.go): the seat's own notes. Every role may
	// keep notes, and nobody reads anybody else's — the routes carry no seat.
	mux.Handle("GET /api/v1/me/notes", s.auth(s.handleListNotes))
	mux.Handle("POST /api/v1/me/notes", s.auth(s.handleCreateNote))
	// Pictures in notes (#344): into the media store, served to their owner.
	// Registered before {id}: "media" is not a note id.
	mux.Handle("POST /api/v1/me/notes/media", s.auth(s.handleUploadNoteMedia))
	mux.Handle("GET /api/v1/me/notes/media/{id}", s.auth(s.handleNoteMedia))
	// The speech model (#348, speech.go): what it is, and the file itself.
	mux.Handle("GET /api/v1/speech/model", s.auth(s.handleSpeechModel))
	mux.Handle("GET /api/v1/speech/model/file", s.auth(s.handleSpeechModelFile))
	mux.Handle("POST /api/v1/speech/synthesize", s.auth(s.handleSynthesize))
	mux.Handle("POST /api/v1/speech/transcribe", s.auth(s.handleTranscribe))
	// The activity log (#363, activity.go): the caller's own, like the notes.
	mux.Handle("POST /api/v1/me/activity", s.auth(s.handleAddActivity))
	mux.Handle("GET /api/v1/me/activity", s.auth(s.handleListActivity))
	mux.Handle("GET /api/v1/me/activity/days", s.auth(s.handleActivityDays))
	mux.Handle("GET /api/v1/me/activity/suggestions", s.auth(s.handleGetSuggestions))
	mux.Handle("POST /api/v1/me/activity/suggestions", s.auth(s.handleSuggest))
	mux.Handle("DELETE /api/v1/me/activity", s.auth(s.handleDeleteActivity))
	mux.Handle("POST /api/v1/me/activity/review", s.auth(s.handleActivityReview))
	// Dictate anywhere (#355, dictation.go): the recognised text, cleaned.
	mux.Handle("POST /api/v1/me/dictation/clean", s.auth(s.handleDictationClean))
	mux.Handle("GET /api/v1/me/notes/{id}", s.auth(s.handleGetNote))
	mux.Handle("PATCH /api/v1/me/notes/{id}", s.auth(s.handleUpdateNote))
	mux.Handle("DELETE /api/v1/me/notes/{id}", s.auth(s.handleDeleteNote))
	mux.Handle("POST /api/v1/me/notes/{id}/summarize", s.auth(s.handleSummarizeNote))
	// The app's claim on /pair and /team/* (#333, applinks.go). Served only
	// when the installation ships an app: otherwise a 404.
	mux.HandleFunc("GET /.well-known/apple-app-site-association", s.handleAppleAppSiteAssociation)
	mux.HandleFunc("GET /.well-known/assetlinks.json", s.handleAssetLinks)

	// Agents & backlog. All roles may read (role-scoped views in the MVP: same
	// data, different write rights).
	anyRole := anyRoleList
	manage := manageRoles
	securityRoles := []string{identity.RoleOrgAdmin, identity.RoleSecurity}

	// Setup: the credential first, then the company, then the People department
	// (setup.go, spec/20). Everything here is also reachable by hand — the setup
	// buys order, not exclusivity.
	mux.Handle("GET /api/v1/setup/state", s.rbac(manage, s.handleSetupState))
	mux.Handle("POST /api/v1/setup/close", s.rbac(manage, s.handleSetupClose))
	mux.Handle("POST /api/v1/setup/reopen", s.rbac(manage, s.handleSetupReopen))
	mux.Handle("POST /api/v1/setup/engine", s.rbac(manage, s.handleSetupEngine))
	mux.Handle("POST /api/v1/setup/org", s.rbac(manage, s.roster(orchestrator.RosterCreated, s.handleSetupOrg)))
	mux.Handle("POST /api/v1/setup/people", s.rbac(manage, s.handleSetupPeople))

	// First steps as a checklist over the real org state (onboarding.go).
	// The audit trail may be read by those it concerns: platform admin,
	// security and auditor. Agent owner and controlling may not — they appear
	// in it themselves.
	mux.Handle("GET /api/v1/audit", s.rbac([]string{identity.RoleOrgAdmin,
		identity.RoleSecurity, identity.RoleAuditor}, s.handleAuditLog))
	// Conversations in the audit (#440): auditor and org admin read and
	// export the conversations they are not in — nobody else does.
	mux.Handle("GET /api/v1/audit/conversations", s.rbac(auditConversationRoles(), s.handleAuditConversations))
	mux.Handle("GET /api/v1/audit/conversations/{id}", s.rbac(auditConversationRoles(), s.handleAuditConversation))
	mux.Handle("GET /api/v1/audit/legacy-threads/{id}", s.rbac(auditConversationRoles(), s.handleAuditLegacyThread))
	mux.Handle("GET /api/v1/onboarding", s.rbac(anyRole, s.handleOnboarding))
	mux.Handle("GET /api/v1/agents", s.rbac(anyRole, s.handleListAgents))
	// Every seat reaches it; who may create what is decided inside: the manage
	// roles any agent, the others a private one where the organisation lets
	// them (FR-004).
	mux.Handle("POST /api/v1/agents", s.rbac(anyRole, s.roster(orchestrator.RosterCreated, s.handleCreateAgent)))
	// Access per agent (FR-004, access_api.go).
	mux.Handle("GET /api/v1/agents/{id}/access", s.agentAccess(anyRole, level(access.Meta), s.handleGetAgentAccess))
	mux.Handle("PUT /api/v1/agents/{id}/access", s.agentAccess(anyRole, level(access.Own), s.handlePutAgentAccess))
	mux.Handle("PUT /api/v1/agents/{id}/owner", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleOrgAdmin}, access.Meta), s.handleSetAgentOwner))
	mux.Handle("POST /api/v1/agents/{id}/break-glass", s.agentAccess(breakGlassRoles, rolesOnly(breakGlassRoles, false), s.handleBreakGlass))
	mux.Handle("GET /api/v1/org/access", s.rbac(anyRole, s.handleGetOrgAccess))
	mux.Handle("PUT /api/v1/org/access", s.rbac([]string{identity.RoleOrgAdmin}, s.handlePutOrgAccess))
	mux.Handle("GET /api/v1/org/messengers", s.rbac(anyRole, s.handleGetOrgMessengers))
	mux.Handle("PUT /api/v1/org/messengers", s.rbac(securityRoles, s.handleSetOrgMessengers))
	mux.Handle("GET /api/v1/org/access/preview", s.rbac([]string{identity.RoleOrgAdmin}, s.handleOrgAccessPreview))
	mux.Handle("GET /api/v1/agents/{id}", s.agentAccess(anyRole, level(access.Meta), s.handleGetAgent))
	mux.Handle("DELETE /api/v1/agents/{id}", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleOrgAdmin}, access.Meta), s.roster(orchestrator.RosterDeleted, s.handleDeleteAgent)))
	mux.Handle("GET /api/v1/agents/{id}/config", s.agentAccess(anyRole, level(access.View), s.handleGetConfig))
	mux.Handle("GET /api/v1/agents/{id}/export", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handleExportAgent))
	mux.Handle("GET /api/v1/agents/{id}/diagnostics", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handleAgentDiagnostics))
	mux.Handle("GET /api/v1/agents/{id}/lint", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handleAgentLint))
	// The work record (workrecord.go, spec/21). It follows the recordings and
	// not the cost figures: a sum says what was spent, a record
	// says how someone worked.
	mux.Handle("GET /api/v1/agents/{id}/work-record", s.agentAccess(append(workRecordRoles(), identity.RoleMember), level(access.View), s.handleWorkRecord))
	mux.Handle("GET /api/v1/agents/{id}/reviews", s.agentAccess(append(workRecordRoles(), identity.RoleMember), level(access.View), s.handleAgentReviews))
	// The workplace: the persistent home as a file tree (files.go). Security
	// may read on top of that — whoever investigates an agent has to see what
	// lies with it. Writing stays with the administrators: a file in the home
	// is configuration of the agent, not an audit action.
	mux.Handle("GET /api/v1/agents/{id}/files", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handleListFiles))
	mux.Handle("GET /api/v1/agents/{id}/host", s.agentAccess(anyRole, level(access.Meta), s.handleAgentHost))
	mux.Handle("PUT /api/v1/agents/{id}/host", s.agentAccess(anyRole, level(access.Own), s.roster(orchestrator.RosterUpdated, s.handleSetAgentHost)))
	mux.Handle("GET /api/v1/agents/{id}/files/tree", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handleFilesTree))
	mux.Handle("GET /api/v1/agents/{id}/files/content", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handleReadFile))
	mux.Handle("GET /api/v1/agents/{id}/files/download", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handleDownloadFile))
	mux.Handle("GET /api/v1/agents/{id}/files/preview", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handlePreviewFile))
	mux.Handle("GET /api/v1/agents/{id}/files/zip", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handleZipFiles))
	mux.Handle("GET /api/v1/agents/{id}/files/usage", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handleFilesUsage))
	mux.Handle("PUT /api/v1/agents/{id}/files/content", s.agentAccess(anyRole, level(access.Own), s.handleWriteFile))
	mux.Handle("POST /api/v1/agents/{id}/files/upload", s.agentAccess(anyRole, level(access.Own), s.handleUploadFiles))
	mux.Handle("POST /api/v1/agents/{id}/files/dir", s.agentAccess(anyRole, level(access.Own), s.handleMkdir))
	mux.Handle("POST /api/v1/agents/{id}/files/move", s.agentAccess(anyRole, level(access.Own), s.handleMoveFile))
	mux.Handle("DELETE /api/v1/agents/{id}/files", s.agentAccess(anyRole, level(access.Own), s.handleDeleteFile))
	mux.Handle("GET /api/v1/skills/covey-agent.zip", s.rbac(anyRole, s.handleDownloadSkill))
	mux.Handle("POST /api/v1/agents/import", s.rbac(manage, s.roster(orchestrator.RosterCreated, s.handleImportAgent)))
	mux.Handle("PUT /api/v1/agents/{id}/config", s.agentAccess(anyRole, level(access.Own), s.handlePutConfig))
	// Overwrite an existing agent from a bundle — the config files only.
	mux.Handle("POST /api/v1/agents/{id}/config/import", s.agentAccess(anyRole, level(access.Own), s.handleImportConfig))
	// AI assistant for adapting agents (config copilot, FR-001): available only
	// when a Claude credential is stored org-wide.
	mux.Handle("GET /api/v1/assist/status", s.rbac(anyRole, s.handleAssistStatus))
	mux.Handle("POST /api/v1/agents/{id}/config/assist", s.agentAccess(anyRole, level(access.Own), s.handleConfigAssist))
	mux.Handle("GET /api/v1/agents/{id}/heartbeats", s.agentAccess(anyRole, level(access.View), s.handleHeartbeats))
	mux.Handle("POST /api/v1/agents/{id}/heartbeats/{name}/fire", s.agentAccess(anyRole, level(access.Work), s.handleFireHeartbeat))
	mux.Handle("GET /api/v1/agents/{id}/routines", s.agentAccess(anyRole, level(access.View), s.handleRoutines))
	mux.Handle("POST /api/v1/agents/{id}/routines/{routine}/run", s.agentAccess(anyRole, level(access.Work), s.handleRunRoutine))
	mux.Handle("DELETE /api/v1/agents/{id}/routines/{routine}", s.agentAccess(anyRole, level(access.Work), s.handleEndRoutine))
	mux.Handle("GET /api/v1/agents/{id}/backlog", s.agentAccess(anyRole, level(access.View), s.handleBacklog))
	mux.Handle("POST /api/v1/agents/{id}/tasks", s.agentAccess(anyRole, level(access.Work), s.handleCreateTask))
	// A developer tool gives work to agents (#1038).
	mux.Handle(mcpRoute, s.rbac(anyRole, s.handleMCP))

	// Conversations (#440): only members read and write. Every seat may talk
	// to people; addressing an agent needs the right to create a task by
	// hand, because that is what it can do (conversations.go).
	mux.Handle("GET /api/v1/conversations", s.rbac(anyRole, s.handleListConversations))
	mux.Handle("POST /api/v1/conversations", s.rbac(anyRole, s.handleCreateConversation))
	mux.Handle("GET /api/v1/conversations/{id}", s.conversationScoped(s.handleGetConversation))
	mux.Handle("PATCH /api/v1/conversations/{id}", s.conversationScoped(s.handleRenameConversation))
	mux.Handle("GET /api/v1/conversations/{id}/messages", s.conversationScoped(s.handleConversationMessages))
	mux.Handle("GET /api/v1/conversations/{id}/speech", s.conversationScoped(s.handleConversationSpeech))
	mux.Handle("GET /api/v1/conversations/{id}/messages/{message}/spoken", s.conversationScoped(s.handleSpokenReply))
	mux.Handle("POST /api/v1/conversations/{id}/greeting", s.conversationScoped(s.handleCallGreeting))
	mux.Handle("POST /api/v1/conversations/{id}/messages", s.conversationScoped(s.handlePostConversationMessage))
	mux.Handle("POST /api/v1/conversations/{id}/messages/{message}/report", s.conversationScoped(s.handleReportMessage))
	mux.Handle("GET /api/v1/reports", s.rbac([]string{identity.RoleOrgAdmin}, s.handleListReports))
	mux.Handle("POST /api/v1/reports/{id}/resolve", s.rbac([]string{identity.RoleOrgAdmin}, s.handleResolveReport))
	mux.Handle("GET /api/v1/blocks", s.rbac(anyRole, s.handleListBlocks))
	mux.Handle("PUT /api/v1/blocks/{id}", s.rbac(anyRole, s.handleBlock))
	mux.Handle("DELETE /api/v1/blocks/{id}", s.rbac(anyRole, s.handleBlock))
	mux.Handle("POST /api/v1/conversations/{id}/read", s.conversationScoped(s.handleConversationRead))
	mux.Handle("PATCH /api/v1/conversations/{id}/me", s.conversationScoped(s.handleConversationMe))
	mux.Handle("POST /api/v1/conversations/{id}/members", s.conversationScoped(s.handleAddConversationMember))
	mux.Handle("DELETE /api/v1/conversations/{id}/members/{kind}/{member}", s.conversationScoped(s.handleRemoveConversationMember))
	// A file of a message (#586): the reader's conversation decides, checked
	// in the handler, since the id names the file and not the conversation.
	mux.Handle("GET /api/v1/chat/attachments/{id}", s.rbac(anyRole, s.handleChatAttachment))
	// The chat with one agent (#298), since #440 an alias onto the person's
	// direct conversation with it, so that the current app keeps working.
	mux.Handle("GET /api/v1/agents/{id}/thread", s.agentAccess(anyRole, level(access.View), s.handleThread))
	// What a person has not read yet (#378): per agent, and the point up to
	// which they have.
	mux.Handle("GET /api/v1/me/threads", s.rbac(anyRole, s.handleMyThreads))
	// Push notifications (#379).
	mux.Handle("POST /api/v1/me/push/devices", s.auth(s.handleRegisterDevice))
	mux.Handle("DELETE /api/v1/me/push/devices/{token}", s.auth(s.handleUnregisterDevice))
	mux.Handle("GET /api/v1/org/push", s.rbac(anyRole, s.handleGetPush))
	mux.Handle("PATCH /api/v1/org/push", s.rbac(manage, s.handleSetPush))
	mux.Handle("POST "+push.RelayPath, http.HandlerFunc(s.handlePushRelay))
	mux.Handle("POST /api/v1/agents/{id}/thread/read", s.agentAccess(anyRole, level(access.View), s.handleThreadRead))
	// Every seat may write to an agent it reaches (#440, chat.Reach); the
	// handler asks the organisation's setting.
	mux.Handle("POST /api/v1/agents/{id}/messages", s.agentAccess(anyRole, level(access.View), s.handleChatMessage))
	mux.Handle("GET /api/v1/me/reachable-agents", s.rbac(anyRole, s.handleReachableAgents))
	mux.Handle("POST /api/v1/agents/{id}/wake", s.agentAccess(anyRole, level(access.Work), s.handleWake))
	// Hiring: the one way out of the draft state, and only a human walks it
	// (hiring.go, spec/20).
	mux.Handle("POST /api/v1/agents/{id}/hire", s.agentAccess(anyRole, level(access.Own), s.roster(orchestrator.RosterHired, s.handleHire)))
	// The applications as one list, decided one by one or several at once —
	// through the same two handlers as above and DELETE /agents/{id}
	// (applications.go, #792).
	mux.Handle("GET /api/v1/applications", s.rbac(manage, s.handleListApplications))
	mux.Handle("POST /api/v1/applications/hire", s.rbac(manage, s.handleHireApplications))
	mux.Handle("POST /api/v1/applications/reject", s.rbac(manage, s.handleRejectApplications))
	mux.Handle("GET /api/v1/names/roll", s.rbac(manage, s.handleRollName))
	mux.Handle("POST /api/v1/names/roll", s.rbac(manage, s.handleRollName))
	// The brief: the agent form ends in an assignment to the People department
	// (hiring.go, spec/20).
	mux.Handle("POST /api/v1/hiring/brief", s.rbac(manage, s.handleHiringBrief))
	mux.Handle("GET /api/v1/hiring/brief/{id}", s.rbac(manage, s.handleHiringBriefStatus))
	mux.Handle("POST /api/v1/agents/{id}/kill", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleOrgAdmin, identity.RoleSecurity}, access.Meta), s.handleKill))
	mux.Handle("POST /api/v1/agents/{id}/resume", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleOrgAdmin, identity.RoleSecurity}, access.Meta), s.roster(orchestrator.RosterUpdated, s.handleResumeAgent)))
	mux.Handle("POST /api/v1/agents/{id}/budget", s.agentAccess(anyRole, level(access.Own), s.handleSetBudget))
	mux.Handle("PATCH /api/v1/agents/{id}/name", s.agentAccess(anyRole, level(access.Own), s.roster(orchestrator.RosterUpdated, s.handleRename)))
	mux.Handle("PATCH /api/v1/agents/{id}/profile", s.agentAccess(anyRole, level(access.Own), s.roster(orchestrator.RosterUpdated, s.handleUpdateAgentProfile)))
	mux.Handle("PATCH /api/v1/agents/{id}/slug", s.agentAccess(anyRole, level(access.Own), s.roster(orchestrator.RosterUpdated, s.handleSetSlug)))
	mux.Handle("PATCH /api/v1/agents/{id}/runtime", s.agentAccess(anyRole, level(access.Own), s.handleSetRuntime))
	mux.Handle("PATCH /api/v1/agents/{id}/model", s.agentAccess(anyRole, level(access.Own), s.handleSetModel))
	mux.Handle("PATCH /api/v1/agents/{id}/effort", s.agentAccess(anyRole, level(access.Own), s.handleSetEffort))
	mux.Handle("PATCH /api/v1/agents/{id}/independence", s.agentAccess(anyRole, level(access.Own), s.handleSetIndependence))
	mux.Handle("PATCH /api/v1/agents/{id}/max-turns", s.agentAccess(anyRole, level(access.Own), s.handleSetMaxTurns))
	mux.Handle("PATCH /api/v1/agents/{id}/recording-level", s.agentAccess(anyRole, level(access.Own), s.handleSetRecordingLevel))
	mux.Handle("PATCH /api/v1/agents/{id}/recording-retention", s.agentAccess(anyRole, level(access.Own), s.handleSetRecordingRetention))
	mux.Handle("PATCH /api/v1/agents/{id}/warm-sandbox", s.agentAccess(anyRole, level(access.Own), s.handleSetWarmSandbox))
	mux.Handle("PATCH /api/v1/agents/{id}/sandbox-image", s.agentAccess(anyRole, level(access.Own), s.handleSetSandboxImage))
	mux.Handle("PATCH /api/v1/agents/{id}/runner-tags", s.agentAccess(anyRole, level(access.Own), s.handleSetRunnerTags))
	mux.Handle("PATCH /api/v1/agents/{id}/services", s.agentAccess(anyRole, level(access.Own), s.handleSetServices))

	// Runners (spec/16). Reading is for everyone who may look at the platform;
	// adding and decommissioning a host is a management act.
	mux.Handle("GET /api/v1/runners", s.rbac(anyRole, s.handleListRunners))
	mux.Handle("GET /api/v1/runners/health", s.rbac(anyRole, s.handleRunnerHealth))
	// The workplaces from the catalogue (spec/16) — readable for everyone who
	// may look at an agent, because that is where they are chosen.
	mux.Handle("GET /api/v1/workplaces", s.rbac(anyRole, s.handleListWorkplaces))
	// Fetch the image before the first agent waits on it. Whoever manages
	// agents may do that — it procures what the instance starts anyway, and
	// changes nothing in the configuration.
	mux.Handle("POST /api/v1/workplaces/{name}/pull", s.rbac(manage, s.handlePullWorkplace))
	// Register an own image — once, with name and description, instead of
	// free text on every agent (spec/16).
	mux.Handle("POST /api/v1/workplaces", s.rbac(manage, s.handleCreateWorkplace))
	mux.Handle("DELETE /api/v1/workplaces/{name}", s.rbac(manage, s.handleDeleteWorkplace))
	// Which images may run BESIDE a sandbox as services (spec/16). Under
	// manage, because extending the list is the privileged act — naming an
	// image, once the list stands, is not.
	mux.Handle("GET /api/v1/service-images", s.rbac(manage, s.handleListServiceImages))
	mux.Handle("POST /api/v1/service-images", s.rbac(manage, s.handleAddServiceImage))
	mux.Handle("DELETE /api/v1/service-images/{id}", s.rbac(manage, s.handleDeleteServiceImage))
	mux.Handle("POST /api/v1/runners/registration-tokens", s.rbac(manage, s.handleCreateRegistrationToken))
	mux.Handle("GET /api/v1/runners/registration-tokens", s.rbac(manage, s.handleListRegistrationTokens))
	// Revoke as an action rather than DELETE on the id: the token is kept as a
	// row (which host came in on it stays answerable), and the ServeMux cannot
	// tell "registration-tokens/{id}" from "{id}/update" anyway.
	mux.Handle("POST /api/v1/runners/registration-tokens/{id}/revoke", s.rbac(manage, s.handleRevokeRegistrationToken))
	mux.Handle("PATCH /api/v1/runners/{id}", s.rbac(manage, s.handleUpdateRunner))
	mux.Handle("POST /api/v1/runners/{id}/pull", s.rbac(manage, s.handlePullOnRunner))
	mux.Handle("POST /api/v1/runners/{id}/update", s.rbac(manage, s.handleUpdateRunnerBinary))
	mux.Handle("DELETE /api/v1/runners/{id}/update", s.rbac(manage, s.handleCancelRunnerUpdate))
	mux.Handle("GET /api/v1/runners/{id}/logs", s.rbac(anyRole, s.handleRunnerLogs))
	mux.Handle("POST /api/v1/runners/{id}/log-level", s.rbac(manage, s.handleSetRunnerLogLevel))
	mux.Handle("DELETE /api/v1/runners/{id}", s.rbac(manage, s.handleDeleteRunner))

	// The home store (spec/16, "Interface"). A store that grows quietly and
	// whose content nobody can see is an operational risk — you notice it when
	// the disk is full.
	mux.Handle("GET /api/v1/agents/{id}/home", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleSecurity}, access.View), s.handleAgentHome))
	mux.Handle("GET /api/v1/agents/{id}/placement", s.agentAccess(anyRole, level(access.View), s.handleAgentPlacement))
	// One state per agent, so there is nothing to list and nothing to pick from
	// (spec/16). What remains is forcing the sync that writes it.
	mux.Handle("POST /api/v1/agents/{id}/home/snapshots", s.agentAccess(anyRole, level(access.Own), s.handleBackupNow))
	// Platform diagnostics: what a restart would run into, and which agent
	// configs need catching up after an upgrade. Both existed only as
	// subcommands, which is to say: only for whoever has a shell on the host.
	// The doctor reads the whole installation — every organisation's
	// workplaces and agents, host paths, images, runners — so it belongs to
	// whoever administers the installation, not to the admin of one tenant.
	mux.Handle("GET /api/v1/platform/doctor", s.platformAdmin(s.handleDoctor))
	// The confirmation that the block store lies in the backup. Not
	// checkable, only to record — and for that very reason its own step, which
	// a human takes (see handleConfirmHomeStoreBackup). It is an
	// instance-wide setting, so the same gate as the doctor it answers.
	mux.Handle("POST /api/v1/platform/doctor/home-store-backup",
		s.platformAdmin(s.handleConfirmHomeStoreBackup))
	mux.Handle("GET /api/v1/platform/lint", s.rbac(append(manage, identity.RoleSecurity), s.handleOrgLint))
	mux.Handle("GET /api/v1/platform/home-store", s.rbac(anyRole, s.handleGetStore))
	mux.Handle("POST /api/v1/platform/home-store/cleanup", s.rbac(manage, s.handleCleanupStore))
	/* Der Schalter für die Triage: lesen darf jede Rolle (die Oberfläche
	   erklärt damit, warum eine Nachricht eine Aufgabe wurde), stellen nur,
	   wer die Organisation führt. */
	/* Was gerade läuft — die Zeile des Überblicks, die sich von allein
	   ändert. Jede Rolle darf sie sehen: Sie sagt, dass etwas geschieht, und
	   nicht, was darin steht. */
	mux.Handle("GET /api/v1/org/running", s.rbac(anyRole, s.handleRunning))
	// Wer ist da (#315). Dieselbe Sichtbarkeit wie „was läuft": Anwesenheit ist
	// eine Auskunft über die Belegschaft, keine über einen einzelnen Menschen.
	mux.Handle("GET /api/v1/org/presence", s.rbac(anyRole, s.handlePresence))
	mux.Handle("GET /api/v1/org/chat-triage", s.rbac(anyRole, s.handleGetTriage))
	mux.Handle("PATCH /api/v1/org/chat-triage", s.rbac(manage, s.handleSetTriage))
	// Configuration changes drafted from the chat (#491), a trial beside the
	// triage switch and for the same roles.
	mux.Handle("GET /api/v1/org/chat-config-proposals", s.rbac(anyRole, s.handleGetChatConfigProposals))
	mux.Handle("PATCH /api/v1/org/chat-config-proposals", s.rbac(manage, s.handleSetChatConfigProposals))
	// Whom a member writes to directly (#440): any agent, or those of their
	// own departments.
	mux.Handle("GET /api/v1/teamsuser", s.rbac(anyRole, s.handleTeamsUserStatus))
	// GitHub Apps: connect the shared App, create an own one, disconnect.
	mux.Handle("GET /api/v1/integrations/github", s.rbac(anyRole, s.handleGitHubAppStatus))
	mux.Handle("POST /api/v1/integrations/github/connect", s.rbac(securityRoles, s.handleGitHubAppConnect))
	mux.Handle("POST /api/v1/integrations/github/manifest", s.rbac(securityRoles, s.handleGitHubAppManifest))
	mux.Handle("DELETE /api/v1/integrations/github", s.rbac(securityRoles, s.handleGitHubAppDisconnect))
	mux.Handle("POST /api/v1/teamsuser/delegate", s.rbac(manage, s.handleTeamsUserDelegate))
	mux.Handle("DELETE /api/v1/teamsuser/delegations/{agent}", s.rbac(manage, s.handleTeamsUserRevoke))
	mux.Handle("GET /api/v1/teamsapp", s.rbac(anyRole, s.handleTeamsAppStatus))
	// The organisation's single sign-on (#723) — its org admin's alone.
	// Requiring it is session-only: the proof that the admin signed in
	// through the provider is the session.
	ssoAdmin := []string{identity.RoleOrgAdmin}
	mux.Handle("GET /api/v1/org/sso", s.rbac(ssoAdmin, s.handleGetOrgSSO))
	mux.Handle("PUT /api/v1/org/sso", s.rbac(ssoAdmin, s.handleSaveOrgSSO))
	mux.Handle("DELETE /api/v1/org/sso", s.rbac(ssoAdmin, s.handleDeleteOrgSSO))
	mux.Handle("PUT /api/v1/org/sso/required", s.rbac(ssoAdmin, s.sessionOnly(s.handleSetOrgSSORequired)))
	mux.Handle("POST /api/v1/org/sso/domains", s.rbac(ssoAdmin, s.handleAddOrgSSODomain))
	mux.Handle("POST /api/v1/org/sso/domains/{domain}/verify", s.rbac(ssoAdmin, s.handleVerifyOrgSSODomain))
	mux.Handle("POST /api/v1/org/sso/domains/{domain}/confirm", s.rbac(ssoAdmin, s.sessionOnly(s.handleConfirmOrgSSODomain)))
	mux.Handle("DELETE /api/v1/org/sso/domains/{domain}", s.rbac(ssoAdmin, s.handleDeleteOrgSSODomain))
	mux.Handle("PUT /api/v1/teamsapp/bot", s.rbac([]string{identity.RoleOrgAdmin}, s.handleTeamsAppSaveBot))
	mux.Handle("DELETE /api/v1/teamsapp/bot", s.rbac([]string{identity.RoleOrgAdmin}, s.handleTeamsAppDeleteBot))
	mux.Handle("GET /api/v1/teamsapp/channels", s.rbac(manage, s.handleTeamsAppChannels))
	mux.Handle("PUT /api/v1/teamsapp/channel-agent", s.rbac(manage, s.handleTeamsAppChannelAgent))
	mux.Handle("GET /api/v1/teamsapp/package", s.rbac(manage, s.handleTeamsAppPackage))
	mux.Handle("GET /api/v1/org/chat-reach", s.rbac(anyRole, s.handleGetReach))
	mux.Handle("PATCH /api/v1/org/chat-reach", s.rbac([]string{identity.RoleOrgAdmin}, s.handleSetReach))
	// The organisation's default tone in the team chat (#457), beside the
	// triage switch and for the same roles.
	mux.Handle("GET /api/v1/org/chat-tone", s.rbac(anyRole, s.handleGetOrgChatTone))
	mux.Handle("PATCH /api/v1/org/chat-tone", s.rbac(manage, s.handleSetOrgChatTone))
	// The voice provider calls speak through (#497, voiceprovider.go).
	mux.Handle("GET /api/v1/org/voice-provider", s.rbac(manage, s.handleGetVoiceProvider))
	mux.Handle("PATCH /api/v1/org/voice-provider", s.rbac(manage, s.handleSetVoiceProvider))
	mux.Handle("POST /api/v1/org/voice-provider/test", s.rbac(manage, s.handleTestVoiceProvider))
	// The provider's named voices (#518, voicelist.go): every member reads
	// them — the voice page and the agent's settings show them.
	mux.Handle("GET /api/v1/org/voice-provider/voices", s.rbac(anyRole, s.handleGetVoiceProviderVoices))
	// The team surface is an opt-in per organisation while it is in beta
	// (#328): every role may read whether it is on — the interface picks its
	// shell by it — and whoever manages the organisation switches it.
	// Automatic access provisioning (#791): read by every role, switched by
	// security — it lets covey create and revoke accounts in foreign systems.
	mux.Handle("GET /api/v1/org/access-provisioning", s.rbac(anyRole, s.handleGetAccessProvisioning))
	mux.Handle("PATCH /api/v1/org/access-provisioning", s.rbac(securityRoles, s.handleSetAccessProvisioning))
	mailAdmins := []string{identity.RoleOrgAdmin}
	getMail, putMail, delMail := s.mailServerHandlers(false)
	mux.Handle("GET /api/v1/org/mail-server", s.rbac(mailAdmins, getMail))
	mux.Handle("PUT /api/v1/org/mail-server", s.rbac(mailAdmins, putMail))
	mux.Handle("DELETE /api/v1/org/mail-server", s.rbac(mailAdmins, delMail))
	mux.Handle("GET /api/v1/org/recording-level", s.rbac(anyRole, s.handleGetOrgRecording))
	mux.Handle("PATCH /api/v1/org/recording-level", s.rbac(securityRoles, s.handleSetOrgRecording))
	mux.Handle("PATCH /api/v1/org/recording-retention", s.rbac(securityRoles, s.handleSetOrgRecordingRetention))
	mux.Handle("PATCH /api/v1/agents/{id}/supervisor", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleOrgAdmin}, access.Meta), s.roster(orchestrator.RosterUpdated, s.handleSetSupervisor)))
	mux.Handle("PATCH /api/v1/agents/{id}/department", s.agentAccess(anyRole, levelOr(access.Own, []string{identity.RoleOrgAdmin}, access.Meta), s.roster(orchestrator.RosterUpdated, s.handleSetAgentDepartment)))
	mux.Handle("PATCH /api/v1/org/humans/{id}/department", s.rbac(manage, s.roster(orchestrator.RosterDepartments, s.handleSetHumanDepartment)))
	mux.Handle("PATCH /api/v1/org/humans/{id}/manager", s.rbac(manage, s.roster(orchestrator.RosterDepartments, s.handleSetHumanManager)))
	mux.Handle("GET /api/v1/departments", s.rbac(anyRole, s.handleListDepartments))
	mux.Handle("POST /api/v1/departments", s.rbac(manage, s.roster(orchestrator.RosterDepartments, s.handleCreateDepartment)))
	mux.Handle("PATCH /api/v1/departments/{id}/name", s.rbac(manage, s.roster(orchestrator.RosterDepartments, s.handleRenameDepartment)))
	mux.Handle("PATCH /api/v1/departments/{id}/color", s.rbac(manage, s.roster(orchestrator.RosterDepartments, s.handleSetDepartmentColor)))
	mux.Handle("DELETE /api/v1/departments/{id}", s.rbac(manage, s.roster(orchestrator.RosterDepartments, s.handleDeleteDepartment)))
	mux.Handle("POST /api/v1/departments/{id}/leads", s.rbac(manage, s.roster(orchestrator.RosterDepartments, s.handleAddDepartmentLead)))
	mux.Handle("DELETE /api/v1/departments/{id}/leads/{member}", s.rbac(manage, s.roster(orchestrator.RosterDepartments, s.handleRemoveDepartmentLead)))
	mux.Handle("GET /api/v1/agents/{id}/webhook", s.agentAccess(anyRole, level(access.Own), s.handleGetAgentWebhook))
	mux.Handle("POST /api/v1/agents/{id}/webhook", s.agentAccess(anyRole, level(access.Own), s.handleEnableAgentWebhook))
	mux.Handle("DELETE /api/v1/agents/{id}/webhook", s.agentAccess(anyRole, level(access.Own), s.handleDisableAgentWebhook))
	// The organisation's own master data: name and what this company does — the
	// context every agent works in (spec/20).
	mux.Handle("GET /api/v1/org", s.rbac(anyRole, s.handleGetOwnOrg))
	// Where the configuration comes from: the interface or a repository (#915).
	mux.Handle("GET /api/v1/org/config-source", s.rbac(anyRole, s.handleGetConfigSource))
	mux.Handle("PUT /api/v1/org/config-source", s.rbac(configSourceRoles, s.handleCloseConfig))
	mux.Handle("DELETE /api/v1/org/config-source", s.rbac(configSourceRoles, s.handleOpenConfig))
	mux.Handle("GET /api/v1/org/repository", s.rbac(configSourceRoles, s.handleGetOrgRepo))
	mux.Handle("PUT /api/v1/org/repository", s.rbac(configSourceRoles, s.handleConnectOrgRepo))
	mux.Handle("DELETE /api/v1/org/repository", s.rbac(configSourceRoles, s.handleDisconnectOrgRepo))
	mux.Handle("POST /api/v1/org/repository/plan", s.rbac(configSourceRoles, s.handlePlanOrgRepo))
	mux.Handle("POST /api/v1/org/repository/commits/{commit}/apply", s.rbac(configSourceRoles, s.handleApplyOrgRepo))
	mux.Handle("PATCH /api/v1/org/description", s.rbac(manage, s.handleSetOwnOrgDescription))
	// Where the source code of this platform lies (spec/21). Master data like the
	// company description — whoever maintains it maintains this too.
	mux.Handle("PATCH /api/v1/org/platform-repo", s.rbac(manage, s.handleSetPlatformRepo))
	mux.Handle("GET /api/v1/org/chart", s.rbac(anyRole, s.handleOrgChart))
	mux.Handle("GET /api/v1/org/humans/{id}", s.rbac(anyRole, s.handleGetHuman))
	mux.Handle("GET /api/v1/org/profile-fields", s.rbac(anyRole, s.handleListProfileFields))
	mux.Handle("POST /api/v1/org/profile-fields", s.rbac([]string{identity.RoleOrgAdmin}, s.handleCreateProfileField))
	mux.Handle("PATCH /api/v1/org/profile-fields/{id}", s.rbac([]string{identity.RoleOrgAdmin}, s.handleRenameProfileField))
	mux.Handle("DELETE /api/v1/org/profile-fields/{id}", s.rbac([]string{identity.RoleOrgAdmin}, s.handleDeleteProfileField))
	mux.Handle("GET /api/v1/runtimes", s.rbac(anyRole, s.handleListRuntimes))
	// The configured workplaces: engine + capacity, assignable (spec/18).
	mux.Handle("GET /api/v1/runtime-instances", s.rbac(anyRole, s.handleListRuntimeInstances))
	mux.Handle("POST /api/v1/runtime-instances", s.rbac(securityRoles, s.handleCreateRuntime))
	mux.Handle("PUT /api/v1/runtime-instances/{id}", s.rbac(securityRoles, s.handleUpdateRuntime))
	mux.Handle("PUT /api/v1/runtime-instances/{id}/endpoint", s.rbac(securityRoles, s.handleSetRuntimeEndpoint))
	mux.Handle("PUT /api/v1/runtime-instances/{id}/env", s.rbac(securityRoles, s.handleSetRuntimeEnv))
	mux.Handle("DELETE /api/v1/runtime-instances/{id}", s.rbac(securityRoles, s.handleDeleteRuntime))
	mux.Handle("POST /api/v1/runtime-instances/{id}/credentials", s.rbac(securityRoles, s.handleAddRuntimeCredential))
	mux.Handle("POST /api/v1/runtime-instances/{id}/credentials/order", s.rbac(securityRoles, s.handleReorderRuntimeCredentials))
	mux.Handle("PATCH /api/v1/runtime-instances/{id}/credentials/{ord}", s.rbac(securityRoles, s.handlePatchRuntimeCredential))
	mux.Handle("DELETE /api/v1/runtime-instances/{id}/credentials/{ord}", s.rbac(securityRoles, s.handleDeleteRuntimeCredential))
	mux.Handle("POST /api/v1/agents/{id}/runtime-instance", s.agentAccess(anyRole, level(access.Own), s.handleAssignRuntime))
	mux.Handle("GET /api/v1/marketplace", s.rbac(anyRole, s.handleMarketplace))
	mux.Handle("POST /api/v1/marketplace/{name}/install", s.rbac(securityRoles, s.handleMarketplaceInstall))
	mux.Handle("GET /api/v1/targets", s.rbac(anyRole, s.handleListTargets))
	mux.Handle("POST /api/v1/targets", s.rbac(securityRoles, s.handleUploadTarget))
	mux.Handle("POST /api/v1/targets/mcp", s.rbac(securityRoles, s.handleCreateMCP))
	mux.Handle("POST /api/v1/targets/{name}/discover", s.rbac(securityRoles, s.handleDiscoverMCP))
	mux.Handle("GET /api/v1/targets/{name}/tools", s.rbac(anyRole, s.handleListMCPTools))
	mux.Handle("GET /api/v1/targets/{name}/setup", s.rbac(anyRole, s.handleTargetSetup))
	mux.Handle("POST /api/v1/targets/{name}/probe", s.rbac(securityRoles, s.handleTargetProbe))
	mux.Handle("PATCH /api/v1/targets/{name}", s.rbac(securityRoles, s.handleToggleTarget))
	mux.Handle("DELETE /api/v1/targets/{name}", s.rbac(securityRoles, s.handleDeleteTarget))
	// What the agent can do in which target system — plugin, access and action
	// list in one place (targets.go).
	mux.Handle("GET /api/v1/agents/{id}/systems", s.agentAccess(anyRole, level(access.View), s.handleAgentSystems))
	mux.Handle("GET /api/v1/agents/{id}/tools/{system}", s.agentAccess(anyRole, level(access.View), s.handleGetAgentTools))
	mux.Handle("PUT /api/v1/agents/{id}/tools/{system}", s.agentAccess(anyRole, rolesOnly(securityRoles, false), s.handleSetAgentTools))
	mux.Handle("GET /api/v1/agents/{id}/recording", s.agentAccess(anyRole, recordingRule(), s.handleRecording))
	// The agent's open browser, live (browser.go, #887).
	mux.Handle("GET /api/v1/agents/{id}/browser", s.agentAccess(anyRole, recordingRule(), s.handleBrowser))
	mux.Handle("POST /api/v1/agents/{id}/browser/control", s.agentAccess(anyRole, browserHandRule(), s.handleBrowserControl))
	mux.Handle("POST /api/v1/agents/{id}/browser/open", s.agentAccess(anyRole, browserHandRule(), s.handleBrowserOpen))
	mux.Handle("POST /api/v1/agents/{id}/browser/input", s.agentAccess(anyRole, browserHandRule(), s.handleBrowserInput))
	mux.Handle("GET /api/v1/recordings/blobs/{id}", s.rbac(anyRole, s.handleRecordingBlob))
	mux.Handle("GET /api/v1/agents/{id}/cost", s.agentAccess(anyRole, levelOr(access.View, []string{identity.RoleControlling, identity.RoleOrgAdmin}, access.Meta), s.handleCost))
	mux.Handle("GET /api/v1/agents/{id}/cost/series", s.agentAccess(anyRole, levelOr(access.View, []string{identity.RoleControlling, identity.RoleOrgAdmin}, access.Meta), s.handleCostSeries))
	mux.Handle("GET /api/v1/cost/org", s.rbac(anyRole, s.handleOrgCost))
	mux.Handle("GET /api/v1/cost/runs", s.rbac(anyRole, s.handleOrgRunCosts))
	mux.Handle("GET /api/v1/agents/{id}/cost/runs", s.agentAccess(anyRole, levelOr(access.View, []string{identity.RoleControlling, identity.RoleOrgAdmin}, access.Meta), s.handleAgentRunCosts))
	// The price list: delivery next to the cost, same scope, same period
	// (spec/17-kpis.md).
	mux.Handle("GET /api/v1/cost/indicators", s.rbac(anyRole, s.handleOrgIndicators))
	// The indicators of ONE agent are the indicator section of the record —
	// the same boundary. The org-wide price list beside it stays open: it
	// groups by indicator key, not by person (spec/17).
	mux.Handle("GET /api/v1/agents/{id}/cost/indicators", s.agentAccess(append(workRecordRoles(), identity.RoleMember), level(access.View), s.handleAgentIndicators))
	// Tasks and wiki pages of every agent the seat sees the work of (#886).
	mux.Handle("GET /api/v1/tasks", s.rbac(anyRole, s.handleAllTasks))
	mux.Handle("GET /api/v1/wiki/pages", s.rbac(anyRole, s.handleAllPages))
	mux.Handle("GET /api/v1/agents/{id}/memories", s.agentAccess(anyRole, level(access.View), s.handleMemories))
	mux.Handle("POST /api/v1/agents/{id}/memories", s.agentAccess(anyRole, level(access.Own), s.handleCreateMemory))
	mux.Handle("GET /api/v1/agents/{id}/wiki/log", s.agentAccess(anyRole, level(access.View), s.handleWikiLog))
	mux.Handle("GET /api/v1/agents/{id}/wiki/health", s.agentAccess(anyRole, level(access.View), s.handleWikiHealth))
	mux.Handle("POST /api/v1/agents/{id}/wiki/consolidate", s.agentAccess(anyRole, level(access.Own), s.handleWikiConsolidate))
	mux.Handle("POST /api/v1/agents/{id}/dreams", s.agentAccess(anyRole, level(access.Own), s.handleStartDream))
	mux.Handle("GET /api/v1/agents/{id}/dreams", s.agentAccess(anyRole, level(access.View), s.handleListDreams))
	mux.Handle("POST /api/v1/dream-actions/{id}/undo", s.rbac(manage, s.handleUndoDreamAction))
	mux.Handle("PATCH /api/v1/memories/{id}", s.pageScoped(anyRole, level(access.Own), s.handleUpdateMemory))
	mux.Handle("DELETE /api/v1/memories/{id}", s.pageScoped(anyRole, level(access.Own), s.handleDeleteMemory))
	mux.Handle("POST /api/v1/tasks/{id}/cancel", s.taskScoped(anyRole, level(access.Work), s.handleCancelTask))
	// The person the task is for and nobody else, whatever they may do with the
	// agent (#962): the handler asks for that.
	mux.Handle("POST /api/v1/tasks/{id}/details", s.taskScoped(anyRole, level(access.Meta), s.handleAgreeDetails))
	mux.Handle("POST /api/v1/tasks/{id}/put-off", s.taskScoped(anyRole, level(access.Work), s.handlePutOffTask))
	mux.Handle("POST /api/v1/tasks/{id}/retry", s.taskScoped(anyRole, level(access.Work), s.handleRetryTask))
	mux.Handle("POST /api/v1/tasks/{id}/archive", s.taskScoped(anyRole, level(access.Work), s.handleArchiveTask))
	mux.Handle("POST /api/v1/agents/{id}/backlog/cleanup", s.agentAccess(anyRole, level(access.Own), s.handleCleanupBacklog))
	mux.Handle("POST /api/v1/tasks/{id}/stage", s.taskScoped(anyRole, level(access.Work), s.handleMoveTask))
	mux.Handle("GET /api/v1/tasks/{id}/transitions", s.taskScoped(anyRole, level(access.View), s.handleTransitions))
	mux.Handle("GET /api/v1/tasks/{id}/notes", s.taskScoped(anyRole, level(access.View), s.handleTaskNotes))
	// Answering a task: the manage roles, and the responsible person (#440,
	// darfAntworten in chat.go).
	mux.Handle("POST /api/v1/tasks/{id}/reply", s.taskScoped(anyRole, level(access.View), s.handleTaskReply))
	/* Reagieren darf jede Rolle: Ein Zeichen an einem Vorgang ändert nichts
	   an ihm, und wer mitlesen darf, darf auch sagen, dass er es gelesen
	   hat. */
	mux.Handle("POST /api/v1/tasks/{id}/reactions", s.taskScoped(anyRole, level(access.View), s.handleReact))

	// Custom stages (kanban overlay, per agent).
	mux.Handle("GET /api/v1/agents/{id}/stages", s.agentAccess(anyRole, level(access.View), s.handleListStages))
	mux.Handle("POST /api/v1/agents/{id}/stages", s.agentAccess(anyRole, level(access.Own), s.handleCreateStage))
	mux.Handle("POST /api/v1/agents/{id}/stages/reorder", s.agentAccess(anyRole, level(access.Own), s.handleReorderStages))
	mux.Handle("PATCH /api/v1/stages/{id}", s.stageScoped(anyRole, level(access.Own), s.handleUpdateStage))
	mux.Handle("DELETE /api/v1/stages/{id}", s.stageScoped(anyRole, level(access.Own), s.handleDeleteStage))

	// Trust layer.
	mux.Handle("GET /api/v1/approvals", s.rbac(anyRole, s.handleListApprovals))
	// Every seat reaches it; the handler decides (FR-004): under the open
	// model the manage roles and security, as before, under the scoped one
	// who may give the agent work, and security.
	mux.Handle("POST /api/v1/approvals/{id}/decide", s.rbac(anyRole, s.handleDecideApproval))

	// The inbox (inbox.go): approvals and open points in ONE list,
	// sortable, filterable and scrollable. Every role may fetch it —
	// controlling gets only the approvals from it, the work record page
	// the handler filters out.
	mux.Handle("GET /api/v1/inbox", s.rbac(anyRole, s.handleInbox))

	// The open points from operations (improvements.go, spec/21): proposal,
	// finding, issue. Whoever it concerns may read — controlling is missing on
	// purpose, what is decided is decided as with the approvals.
	mux.Handle("GET /api/v1/improvements", s.rbac(improvementReadRoles(), s.handleListImprovements))
	mux.Handle("GET /api/v1/improvements/{id}", s.rbac(improvementReadRoles(), s.handleGetImprovement))
	mux.Handle("POST /api/v1/improvements/{id}/decide",
		s.rbac(append(manage, identity.RoleSecurity), s.handleDecideImprovement))
	mux.Handle("GET /api/v1/guardrails", s.rbac(anyRole, s.handleListGuardrails))
	mux.Handle("POST /api/v1/guardrails", s.rbac(securityRoles, s.handleCreateGuardrail))
	mux.Handle("PATCH /api/v1/guardrails/{id}", s.rbac(securityRoles, s.handleUpdateGuardrail))
	mux.Handle("DELETE /api/v1/guardrails/{id}", s.rbac(securityRoles, s.handleDeleteGuardrail))
	mux.Handle("POST /api/v1/guardrails/test", s.rbac(anyRole, s.handleTestGuardrail))
	mux.Handle("GET /api/v1/guardrails/events", s.rbac(anyRole, s.handleGuardrailEvents))
	// Egress: status, templates, per-agent assignment, decision log.
	mux.Handle("GET /api/v1/egress", s.rbac(anyRole, s.handleEgressStatus))
	mux.Handle("PATCH /api/v1/egress/open", s.rbac(securityRoles, s.handleSetEgressOpen))
	mux.Handle("POST /api/v1/egress/defaults", s.rbac(securityRoles, s.handleAddEgressDefaultHost))
	mux.Handle("DELETE /api/v1/egress/defaults/{id}", s.rbac(securityRoles, s.handleDeleteEgressDefaultHost))
	mux.Handle("GET /api/v1/egress/templates", s.rbac(anyRole, s.handleListEgressTemplates))
	mux.Handle("POST /api/v1/egress/templates", s.rbac(securityRoles, s.handleCreateEgressTemplate))
	mux.Handle("DELETE /api/v1/egress/templates/{id}", s.rbac(securityRoles, s.handleDeleteEgressTemplate))
	mux.Handle("POST /api/v1/egress/templates/{id}/hosts", s.rbac(securityRoles, s.handleAddEgressTemplateHost))
	mux.Handle("DELETE /api/v1/egress/template-hosts/{id}", s.rbac(securityRoles, s.handleDeleteEgressTemplateHost))
	mux.Handle("GET /api/v1/egress/log", s.rbac(anyRole, s.handleEgressLog))
	mux.Handle("GET /api/v1/egress/stats", s.rbac(anyRole, s.handleEgressStats))
	mux.Handle("GET /api/v1/egress/builtin", s.rbac(anyRole, s.handleListEgressBuiltins))
	mux.Handle("POST /api/v1/egress/builtin/{slug}", s.rbac(securityRoles, s.handleImportEgressBuiltin))
	mux.Handle("GET /api/v1/agents/{id}/egress", s.agentAccess(anyRole, level(access.View), s.handleAgentEgress))
	mux.Handle("PUT /api/v1/agents/{id}/egress/templates/{tid}", s.agentAccess(anyRole, rolesOnly(securityRoles, false), s.handleAssignEgressTemplate))
	mux.Handle("DELETE /api/v1/agents/{id}/egress/templates/{tid}", s.agentAccess(anyRole, rolesOnly(securityRoles, false), s.handleUnassignEgressTemplate))
	mux.Handle("POST /api/v1/agents/{id}/egress/hosts", s.agentAccess(anyRole, rolesOnly(securityRoles, false), s.handleAddAgentEgressHost))
	mux.Handle("DELETE /api/v1/agents/{id}/egress/hosts/{hid}", s.agentAccess(anyRole, rolesOnly(securityRoles, false), s.handleDeleteAgentEgressHost))
	mux.Handle("GET /api/v1/secrets", s.rbac(securityRoles, s.handleListSecrets))
	mux.Handle("PUT /api/v1/secrets/{key}", s.rbac(securityRoles, s.handlePutSecret))
	mux.Handle("PATCH /api/v1/secrets/{key}", s.rbac(securityRoles, s.handlePatchSecret))
	mux.Handle("DELETE /api/v1/secrets/{key}", s.rbac(securityRoles, s.handleDeleteSecret))
	// Several values under one key (spec/04) — storage only; what they are used
	// for lives under /runtimes.
	mux.Handle("POST /api/v1/secrets/{key}/values", s.rbac(securityRoles, s.handleAddSecretValue))
	mux.Handle("DELETE /api/v1/secrets/{key}/values/{slot}", s.rbac(securityRoles, s.handleDeleteSecretValue))
	mux.Handle("PUT /api/v1/secrets/{key}/agents/{agentID}", s.rbac(securityRoles, s.handleAssignSecret))
	mux.Handle("DELETE /api/v1/secrets/{key}/agents/{agentID}", s.rbac(securityRoles, s.handleUnassignSecret))
	mux.Handle("GET /api/v1/agents/{id}/logins", s.agentAccess(anyRole, loginRule(), s.handleListLogins))
	mux.Handle("PUT /api/v1/agents/{id}/logins", s.agentAccess(anyRole, loginRule(), s.handlePutLogin))
	mux.Handle("DELETE /api/v1/agents/{id}/logins", s.agentAccess(anyRole, loginRule(), s.handleDeleteLogin))
	mux.Handle("GET /api/v1/agents/{id}/sessions", s.agentAccess(anyRole, loginRule(), s.handleListSignedIn))
	mux.Handle("DELETE /api/v1/agents/{id}/sessions", s.agentAccess(anyRole, loginRule(), s.handleSignOut))
	mux.Handle("GET /api/v1/agents/{id}/wallet", s.agentAccess(anyRole, walletRule(), s.handleGetWallet))
	mux.Handle("PUT /api/v1/agents/{id}/wallet", s.agentAccess(anyRole, walletChangeRule(), s.handlePutWallet))
	mux.Handle("DELETE /api/v1/agents/{id}/wallet", s.agentAccess(anyRole, walletChangeRule(), s.handleDeleteWallet))
	mux.Handle("GET /api/v1/agents/{id}/notices", s.agentAccess(anyRole, level(access.View), s.handleGetNotices))
	mux.Handle("PUT /api/v1/agents/{id}/notices", s.agentAccess(anyRole, level(access.View), s.handlePutNotices))
	mux.Handle("POST /api/v1/agents/{id}/notices/{notice}/mute", s.agentAccess(anyRole, level(access.View), s.handleMuteNotice))
	mux.Handle("DELETE /api/v1/agents/{id}/notices/muted/{mute}", s.agentAccess(anyRole, level(access.View), s.handleUnmuteNotice))
	mux.Handle("GET /api/v1/agents/{id}/mailbox", s.agentAccess(anyRole, accessRule{need: access.Meta}, s.handleGetMailbox))
	mux.Handle("POST /api/v1/agents/{id}/mailbox", s.agentAccess(anyRole, walletChangeRule(), s.handleGiveMailbox))
	mux.Handle("PUT /api/v1/agents/{id}/mailbox", s.agentAccess(anyRole, walletChangeRule(), s.handlePutMailbox))
	mux.Handle("PATCH /api/v1/agents/{id}/mailbox", s.agentAccess(anyRole, walletChangeRule(), s.handlePatchMailbox))
	mux.Handle("DELETE /api/v1/agents/{id}/mailbox", s.agentAccess(anyRole, walletChangeRule(), s.handleDeleteMailbox))
	mux.Handle("POST /api/v1/agents/{id}/mailbox/find", s.agentAccess(anyRole, walletChangeRule(), s.handleFindMailServer))
	mux.Handle("GET /api/v1/agents/{id}/secrets", s.agentAccess(anyRole, rolesOnly(securityRoles, true), s.handleListAgentSecrets))
	mux.Handle("PUT /api/v1/agents/{id}/secrets/{key}", s.agentAccess(anyRole, rolesOnly(securityRoles, true), s.handlePutAgentSecret))
	mux.Handle("PATCH /api/v1/agents/{id}/secrets/{key}", s.agentAccess(anyRole, rolesOnly(securityRoles, true), s.handlePatchAgentSecret))
	mux.Handle("DELETE /api/v1/agents/{id}/secrets/{key}", s.agentAccess(anyRole, rolesOnly(securityRoles, true), s.handleDeleteAgentSecret))
	mux.Handle("POST /api/v1/fleet/kill", s.rbac(securityRoles, s.handleFleetKill))
	mux.Handle("POST /api/v1/fleet/resume", s.rbac(securityRoles, s.roster(orchestrator.RosterUpdated, s.handleFleetResume)))
	mux.Handle("GET /api/v1/fleet", s.rbac(anyRole, s.handleFleetStatus))

	// Agent skills: org library, linking, agent-owned capabilities
	// (agentskills.go). Every role may read — skills are procedures, not
	// secrets, and thus stand on the same level as the agent config.
	// The route /api/v1/skills/covey-agent.zip further up is something else
	// (the Claude Code skill to download) and, as a literal segment, takes
	// precedence over the {id} placeholder.
	// Workflows (workflows.go, #564). Reading is for everyone in the
	// organisation; writing a definition and starting a run by hand for those
	// who manage agents; a decision checks its person in the handler.
	mux.Handle("GET /api/v1/workflows", s.rbac(anyRole, s.handleListWorkflows))
	mux.Handle("POST /api/v1/workflows", s.rbac(manage, s.handleCreateWorkflow))
	mux.Handle("POST /api/v1/workflows/check", s.rbac(manage, s.handleCheckWorkflow))
	mux.Handle("GET /api/v1/workflows/mine", s.rbac(anyRole, s.handleMyApprovals))
	mux.Handle("GET /api/v1/workflows/{slug}", s.rbac(anyRole, s.workflowRef(s.handleGetWorkflow)))
	mux.Handle("PUT /api/v1/workflows/{slug}", s.rbac(manage, s.workflowRef(s.handlePutWorkflow)))
	mux.Handle("DELETE /api/v1/workflows/{slug}", s.rbac(manage, s.workflowRef(s.handleDeleteWorkflow)))
	mux.Handle("GET /api/v1/workflows/{slug}/runs", s.rbac(anyRole, s.workflowRef(s.handleListRuns)))
	mux.Handle("POST /api/v1/workflows/{slug}/runs", s.rbac(manage, s.workflowRef(s.handleStartRun)))
	mux.Handle("GET /api/v1/workflows/{slug}/runs/{id}", s.rbac(anyRole, s.workflowRef(s.handleGetRun)))
	mux.Handle("POST /api/v1/workflows/{slug}/runs/{id}/decide", s.rbac(anyRole, s.workflowRef(s.handleDecideRun)))
	mux.Handle("POST /api/v1/workflows/{slug}/runs/{id}/cancel", s.rbac(manage, s.workflowRef(s.handleCancelRun)))
	mux.Handle("POST /api/v1/workflows/{slug}/runs/{id}/events", s.rbac(manage, s.workflowRef(s.handleRunEvent)))
	mux.Handle("POST /api/v1/workflows/{slug}/token", s.rbac(manage, s.workflowRef(s.handleWorkflowToken)))
	mux.Handle("DELETE /api/v1/workflows/{slug}/token", s.rbac(manage, s.workflowRef(s.handleWorkflowToken)))
	mux.Handle("GET /api/v1/skills", s.rbac(anyRole, s.handleListSkills))
	mux.Handle("POST /api/v1/skills", s.rbac(manage, s.handleCreateSkill))
	mux.Handle("POST /api/v1/skills/import", s.rbac(manage, s.handleImportLibrarySkills))
	mux.Handle("GET /api/v1/skills/{id}", s.rbac(anyRole, s.handleGetSkill))
	mux.Handle("PUT /api/v1/skills/{id}", s.rbac(manage, s.handlePutSkill))
	mux.Handle("DELETE /api/v1/skills/{id}", s.rbac(manage, s.handleDeleteSkill))
	mux.Handle("PUT /api/v1/skills/{id}/agents/{agentID}", s.rbac(manage, s.handleAssignSkill))
	mux.Handle("DELETE /api/v1/skills/{id}/agents/{agentID}", s.rbac(manage, s.handleUnassignSkill))
	mux.Handle("GET /api/v1/agents/{id}/skills", s.agentAccess(anyRole, level(access.View), s.handleAgentSkills))
	mux.Handle("POST /api/v1/agents/{id}/skills", s.agentAccess(anyRole, level(access.Own), s.handleCreateAgentSkill))
	mux.Handle("POST /api/v1/agents/{id}/skills/import", s.agentAccess(anyRole, level(access.Own), s.handleImportAgentSkills))

	// Voices: the style library beside the skills (spec/24). Read for every
	// role — a voice describes how to write, not a secret — changed by the
	// manage roles, including the release: that is the moment a description of
	// somebody's hand starts appearing in every prompt of every agent that
	// carries it.
	mux.Handle("GET /api/v1/voices", s.rbac(anyRole, s.handleListVoices))
	mux.Handle("POST /api/v1/voices", s.rbac(manage, s.handleCreateVoice))
	mux.Handle("GET /api/v1/voices/{id}", s.rbac(anyRole, s.handleGetVoice))
	mux.Handle("DELETE /api/v1/voices/{id}", s.rbac(manage, s.handleDeleteVoice))
	mux.Handle("POST /api/v1/voices/{id}/documents", s.rbac(manage, s.handleAddVoiceDocument))
	mux.Handle("DELETE /api/v1/voices/{id}/documents/{docID}", s.rbac(manage, s.handleDeleteVoiceDocument))
	mux.Handle("POST /api/v1/voices/{id}/build", s.rbac(manage, s.handleBuildVoice))
	mux.Handle("POST /api/v1/voices/{id}/release", s.rbac(manage, s.handleReleaseVoiceCard))
	// The guided way (#458): what a voice is for, a voice from a description,
	// a sample to hear it, and a revision by instruction. Each of the last
	// three is one bounded model call; the preview too is a manage action —
	// it changes nothing, but it costs, and it belongs to building a voice.
	mux.Handle("PATCH /api/v1/voices/{id}", s.rbac(manage, s.handlePatchVoice))
	mux.Handle("POST /api/v1/voices/{id}/describe", s.rbac(manage, s.handleDescribeVoice))
	mux.Handle("POST /api/v1/voices/{id}/preview", s.rbac(manage, s.handlePreviewVoice))
	mux.Handle("POST /api/v1/voices/{id}/refine", s.rbac(manage, s.handleRefineVoice))
	// How the agents carrying a voice talk in the team chat (#457).
	mux.Handle("PUT /api/v1/voices/{id}/chat-tone", s.rbac(manage, s.handleSetVoiceChatTone))
	mux.Handle("PUT /api/v1/voices/{id}/speech", s.rbac(manage, s.handleSetVoiceSpeech))
	// The correction pairs (spec/24). The approval gate fills them by itself;
	// the POST is the way in for the other source — a plugin that notices
	// somebody editing a published text, which lives in the pack and must not
	// need a change here to reach a voice.
	mux.Handle("GET /api/v1/voices/{id}/corrections", s.rbac(anyRole, s.handleListVoiceCorrections))
	mux.Handle("POST /api/v1/voices/{id}/corrections", s.rbac(manage, s.handleAddVoiceCorrection))
	mux.Handle("DELETE /api/v1/voices/{id}/corrections/{correctionID}", s.rbac(manage, s.handleDeleteVoiceCorrection))
	mux.Handle("PUT /api/v1/agents/{id}/voice", s.agentAccess(anyRole, level(access.Own), s.handleSetAgentVoice))
	// Voices per occasion, chosen by who is spoken to (#471): the agent's
	// slots, the organisation's defaults, a department's line and voices,
	// and the table of who gets what.
	mux.Handle("GET /api/v1/agents/{id}/voices", s.agentAccess(anyRole, level(access.View), s.handleGetAgentVoices))
	// Which voice at the provider the agent speaks with in a call, and why (#518).
	mux.Handle("GET /api/v1/agents/{id}/spoken-voice", s.agentAccess(anyRole, level(access.View), s.handleAgentSpokenVoice))
	mux.Handle("PUT /api/v1/agents/{id}/voices", s.agentAccess(anyRole, level(access.Own), s.handleSetAgentVoices))
	mux.Handle("GET /api/v1/org/voices", s.rbac(anyRole, s.handleGetOrgVoices))
	mux.Handle("PATCH /api/v1/org/voices", s.rbac(manage, s.handleSetOrgVoices))
	mux.Handle("PATCH /api/v1/departments/{id}/audience", s.rbac(manage, s.handleSetDepartmentAudience))
	mux.Handle("PUT /api/v1/departments/{id}/voices", s.rbac(manage, s.handleSetDepartmentVoices))
	mux.Handle("GET /api/v1/voices/assignments", s.rbac(anyRole, s.handleVoiceAssignments))

	// Template library.
	mux.Handle("GET /api/v1/templates", s.rbac(anyRole, s.handleListTemplates))
	mux.Handle("GET /api/v1/templates/{id}", s.rbac(anyRole, s.handleGetTemplate))
	mux.Handle("POST /api/v1/templates", s.rbac(manage, s.handleSaveTemplate))
	mux.Handle("DELETE /api/v1/templates/{id}", s.rbac(manage, s.handleDeleteTemplate))
	mux.Handle("POST /api/v1/templates/{id}/instantiate", s.rbac(manage, s.roster(orchestrator.RosterCreated, s.handleInstantiateTemplate)))

	// Administration: user and tenant management (org_admin only).
	adminOnly := []string{identity.RoleOrgAdmin}
	mux.Handle("GET /api/v1/users", s.rbac(adminOnly, s.handleListUsers))
	mux.Handle("POST /api/v1/users", s.rbac(adminOnly, s.handleCreateUser))
	// Inviting people instead of creating them (#1026).
	mux.Handle("GET /api/v1/org/invitations", s.rbac(adminOnly, s.handleListInvitations))
	mux.Handle("POST /api/v1/org/invitations", s.rbac(adminOnly, s.handleInvite))
	mux.Handle("DELETE /api/v1/org/invitations/{id}", s.rbac(adminOnly, s.handleWithdrawInvitation))
	mux.Handle("PATCH /api/v1/users/{id}", s.rbac(adminOnly, s.handleUpdateUser))
	mux.Handle("DELETE /api/v1/users/{id}", s.rbac(adminOnly, s.handleDeleteUser))
	// The tenants belong to the instance, not to an organisation: system_admin
	// instead of org_admin (FR-003, finding F). The old addresses under /orgs
	// are gone — they were reachable for every organisation.
	mux.Handle("GET /api/v1/platform/statistics", s.platformAdmin(s.handlePlatformStats))
	mux.Handle("GET /api/v1/platform/orgs", s.platformAdmin(s.handleListOrgs))
	mux.Handle("POST /api/v1/platform/orgs", s.platformAdmin(s.handleCreateOrg))
	mux.Handle("PATCH /api/v1/platform/orgs/{id}", s.platformAdmin(s.handleUpdateOrg))
	mux.Handle("DELETE /api/v1/platform/orgs/{id}", s.platformAdmin(s.handleDeleteOrg))
	// Seats handed out by the instance: one account in several organisations
	// (#262). Addressed by account, because that is the row the operator sees.
	mux.Handle("POST /api/v1/platform/orgs/{id}/members", s.platformAdmin(s.handleAddOrgMember))
	mux.Handle("PATCH /api/v1/platform/orgs/{id}/members/{account}", s.platformAdmin(s.handleUpdateOrgMember))
	mux.Handle("DELETE /api/v1/platform/orgs/{id}/members/{account}", s.platformAdmin(s.handleRemoveOrgMember))
	// The rest of instance administration: the accounts themselves, the switches
	// of the installation and the waitlist codes (internal/httpapi/platform.go).
	mux.Handle("GET /api/v1/platform/accounts", s.platformAdmin(s.handleListAccounts))
	mux.Handle("PATCH /api/v1/platform/accounts/{id}", s.platformAdmin(s.handleSetAccountPlatformRole))
	// Deleting a login with all its seats (#732): session only, like every
	// move that cannot be taken back.
	mux.Handle("DELETE /api/v1/platform/accounts/{id}", s.platformAdmin(s.sessionOnly(s.handleDeleteAccount)))
	mux.Handle("GET /api/v1/platform/workspaces", s.platformAdmin(s.handleListWorkspaces))
	mux.Handle("GET /api/v1/platform/workspaces/total", s.platformAdmin(s.handleWorkspaceTotal))
	mux.Handle("PATCH /api/v1/platform/workspaces/{id}", s.platformAdmin(s.handleSetWorkspaceLimit))
	mux.Handle("POST /api/v1/platform/workspaces/{id}/inspection", s.platformAdmin(s.sessionOnly(s.handleInspectWorkspace)))
	mux.Handle("DELETE /api/v1/platform/workspaces/{id}/inspection", s.platformAdmin(s.handleLeaveWorkspace))
	// What was reported in personal workspaces (#1033): the operators are who
	// a person there can turn to.
	mux.Handle("GET /api/v1/platform/reports", s.platformAdmin(s.handleListWorkspaceReports))
	mux.Handle("POST /api/v1/platform/reports/{id}/resolve", s.platformAdmin(s.handleResolveWorkspaceReport))
	mux.Handle("GET /api/v1/platform/settings", s.platformAdmin(s.handleListSettings))
	mux.Handle("PUT /api/v1/platform/settings/{key}", s.platformAdmin(s.handleSetSetting))
	mux.Handle("GET /api/v1/platform/messengers", s.platformAdmin(s.handlePlatformMessengers))
	mux.Handle("POST /api/v1/platform/mail/test", s.platformAdmin(s.handleTestMail))
	getMailP, putMailP, delMailP := s.mailServerHandlers(true)
	mux.Handle("GET /api/v1/platform/mail-server", s.platformAdmin(getMailP))
	mux.Handle("PUT /api/v1/platform/mail-server", s.platformAdmin(putMailP))
	mux.Handle("DELETE /api/v1/platform/mail-server", s.platformAdmin(delMailP))
	mux.Handle("GET /api/v1/platform/push", s.platformAdmin(s.handleGetPlatformPush))
	mux.Handle("PATCH /api/v1/platform/push", s.platformAdmin(s.handleSetPlatformPush))
	mux.Handle("PUT /api/v1/platform/push/credentials", s.platformAdmin(s.handleSetPushCredentials))
	mux.Handle("DELETE /api/v1/platform/push/credentials", s.platformAdmin(s.handleDeletePushCredentials))
	mux.Handle("POST /api/v1/platform/push/test", s.platformAdmin(s.handleTestPush))
	mux.Handle("GET /api/v1/platform/waitlist-codes", s.platformAdmin(s.handleListWaitlistCodes))
	mux.Handle("POST /api/v1/platform/waitlist-codes", s.platformAdmin(s.handleCreateWaitlistCode))
	mux.Handle("DELETE /api/v1/platform/waitlist-codes/{hash}", s.platformAdmin(s.handleRevokeWaitlistCode))

	// Live updates.
	mux.Handle("GET /api/v1/events", s.auth(s.handleSSE))

	// Request log (platform diagnostics): the HTTP requests at the edges.
	mux.Handle("GET /api/v1/platform/requests", s.rbac(securityRoles, s.handleListRequests))
	mux.Handle("GET /api/v1/platform/requests/{id}", s.rbac(securityRoles, s.handleGetRequest))
	mux.Handle("DELETE /api/v1/platform/requests", s.rbac(securityRoles, s.handleClearRequests))

	// Machine endpoints (auth of their own: HMAC, trigger token or daemon JWT).
	// Both go through logIncoming — also (and especially) when they are
	// rejected: a webhook that fails on the signature is the most common
	// question when hooking up a target system.
	mux.HandleFunc("POST /api/webhooks/{system}/{agent}", s.logIncoming(s.handleTargetWebhook))
	// An organisation's Teams bot (#710, #715): one messaging endpoint per
	// bot.
	mux.HandleFunc("POST /api/webhooks/teamsapp/{bot}", s.logIncoming(s.handleTeamsAppWebhook))
	mux.HandleFunc("GET "+connectCallback, s.handleConnectCallback)
	mux.HandleFunc("GET /api/teamsuser/callback", s.handleTeamsUserCallback)
	// GitHub App flows come back here (public; bound by sealed state + flow
	// cookie), and every organisation's App webhooks arrive at one address.
	mux.HandleFunc("GET "+ghManifestBack, s.handleGitHubManifestReturn)
	mux.HandleFunc("GET "+ghInstallBack, s.handleGitHubInstallReturn)
	mux.HandleFunc("POST /api/webhooks/github-app", s.logIncoming(s.handleGitHubAppWebhook))
	mux.HandleFunc("GET /api/teamsapp/signin", s.handleTeamsAppPersonSignIn)
	mux.HandleFunc("GET /api/teamsapp/person-callback", s.handleTeamsAppPersonCallback)
	mux.HandleFunc("POST /api/trigger/{token}", s.logIncoming(s.handleAgentTrigger))
	// A workflow's own doors (#566): the same webhook parsing and the same
	// token trigger, delivered to the workflow instead of an agent.
	mux.HandleFunc("POST /api/webhooks/{system}/workflows/{id}", s.logIncoming(s.handleWorkflowWebhook))
	mux.HandleFunc("POST /api/trigger/workflows/{token}", s.logIncoming(s.handleWorkflowTrigger))
	mux.HandleFunc("GET /api/daemon/ws", s.handleDaemonWS)
	// The model access of the personal workspaces' sandboxes, with a token of
	// its own (internal/workspace).
	if s.Workspaces != nil {
		mux.Handle(workspace.GatewayPath+"/", &workspace.Gateway{Store: s.Workspaces, Identity: s.Identity,
			Upstream: claudeapi.BaseURL})
	}

	// The runner API (spec/16): a runner's only interface to the platform,
	// authenticated with its own token and scoped to its organisation. Its
	// first user is the egress proxy, which used to read its allowlist from
	// Postgres itself.
	mux.Handle("GET /api/runner/v1/egress/allowlist", s.runnerAuth(s.handleRunnerAllowlist))
	mux.Handle("POST /api/runner/v1/egress/decisions", s.runnerAuth(s.handleRunnerDecisions))
	mux.Handle("GET /api/runner/ws", s.runnerAuth(s.handleRunnerWS))
	mux.Handle("GET /api/runner/v1/whoami", s.runnerAuth(s.handleRunnerWhoami))
	// Registration carries its own authentication: whoever registers has
	// nothing to log in with, and the registration token names the
	// organisation the runner will belong to.
	mux.HandleFunc("POST /api/runner/v1/register", s.handleRunnerRegister)
	// The home store for a remote runner. One path, three methods: is the block
	// there, give it to me, take it.
	for _, method := range []string{"HEAD", "GET", "PUT"} {
		mux.Handle(method+" /api/runner/v1/blocks/{hash}", s.runnerAuth(s.handleRunnerBlock))
	}
	// The bundled question sits beside the single one, not under {hash}: it is
	// about many blocks and belongs to no single hash.
	mux.Handle("POST /api/runner/v1/blocks-have", s.runnerAuth(s.handleRunnerBlocksHave))

	// This instance's installation script — deliberately without a login:
	// whoever fetches it has nothing yet to log in with. It ships its own
	// version along, so that a runner installed through it matches the server
	// (spec/16, "protocol version").
	mux.HandleFunc("GET /install.sh", s.handleInstallScript)

	// Embedded SPA together with the pre-rendered public website.
	if s.WebFS != nil {
		mux.HandleFunc("GET /robots.txt", s.handleRobots)
		mux.Handle("/", s.spaHandler(s.WebFS))
	}
	// The audit trail sits INSIDE, directly around the mux: it needs the
	// principal that the auth middleware sets per route, and the status code
	// that the handler writes.
	// Put the protective headers on EVERYTHING, not just on the interface: a
	// 404 and every API response come from the same origin too, and an endpoint
	// that forgets them is exactly the gap nobody goes looking for. Handlers
	// with ideas of their own (the file preview sets a stricter CSP) simply
	// override them afterwards.
	s.inside = s.mitAuditSpur(mux)
	return s.mitSchutzHeadern(mitKompression(s.inside))
}

// mitSchutzHeadern sets the security headers before every response.
func (s *Server) mitSchutzHeadern(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		setzeSchutzHeader(w)
		// HSTS only on an instance that actually runs over HTTPS (CookieSecure
		// is the same switch). On a local HTTP instance the header would nail
		// the browser to https for months and block the way in.
		if s.CookieSecure {
			if wert := hstsHeader(s.HSTS); wert != "" {
				w.Header().Set("Strict-Transport-Security", wert)
			}
		}
		next.ServeHTTP(w, r)
	})
}

// hstsHeader turns the setting into the header — or into nothing.
//
// The default reaches this host and no further. What we can promise is that
// THIS name speaks HTTPS; whether every sibling under the domain does is not
// ours to say, and a browser remembers the claim for a year (#132).
func hstsHeader(einstellung string) string {
	switch einstellung {
	case "off":
		return ""
	case "subdomains":
		return "max-age=31536000; includeSubDomains"
	default:
		return "max-age=31536000"
	}
}

// --- Helpers ---

// baseCtx is the server's lifecycle, with a fallback for tests.
func (s *Server) baseCtx() context.Context {
	if s.BaseCtx != nil {
		return s.BaseCtx
	}
	return context.Background()
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}

func writeErr(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}

func readJSON(r *http.Request, v any) error {
	return json.NewDecoder(http.MaxBytesReader(nil, r.Body, 4<<20)).Decode(v)
}

func mapErr(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, agents.ErrNotFound), errors.Is(err, backlog.ErrNotFound),
		errors.Is(err, observability.ErrNotFound), errors.Is(err, secrets.ErrNotFound),
		errors.Is(err, org.ErrNotFound), errors.Is(err, org.ErrDeptNotFound),
		errors.Is(err, accounts.ErrNotFound), errors.Is(err, runnerstore.ErrNotFound),
		// Every store's "not found" belongs here, and not in the handler that
		// happens to call it. Three of these reached the client as a 500 with
		// the store's own wording in the body, because no handler mapped them
		// at all (egress, guardrails, runtimes); the rest were mapped in SOME
		// handlers and not others — GET /templates/{id} answered 500 while the
		// delete and the instantiate beside it answered 404 for the same
		// sentinel. A rule that has to be repeated per call site is a rule
		// that gets missed at the next one.
		//
		// The handlers that answer with a sentence of their own ("a bundled
		// template cannot be deleted") return before this and keep it. What
		// arrives here is the flat "not found" — which is also the right
		// answer for "not yours", since the queries behind these are all
		// org-scoped.
		errors.Is(err, egress.ErrNotFound), errors.Is(err, guardrails.ErrNotFound),
		errors.Is(err, runtimes.ErrNotFound), errors.Is(err, templates.ErrNotFound),
		errors.Is(err, skills.ErrNotFound), errors.Is(err, workplaces.ErrNotFound),
		errors.Is(err, targetstore.ErrNotFound), errors.Is(err, sandboxfs.ErrNotFound),
		errors.Is(err, marketplace.ErrNotFound), errors.Is(err, chat.ErrNotFound),
		errors.Is(err, workspace.ErrNotFound), errors.Is(err, pgx.ErrNoRows):
		writeErr(w, http.StatusNotFound, "not found")
	case errors.Is(err, org.ErrBadInvitation):
		writeErr(w, http.StatusGone, err.Error())
	case errors.Is(err, backlog.ErrInvalidTransition),
		errors.Is(err, backlog.ErrStageContradictsState),
		errors.Is(err, org.ErrLastAdmin), errors.Is(err, org.ErrEmailTaken),
		errors.Is(err, org.ErrAlreadyMember), errors.Is(err, org.ErrTooManyInvitations), errors.Is(err, org.ErrUnconfirmedInvitee),
		errors.Is(err, org.ErrSharedLogin),
		errors.Is(err, org.ErrUnconfirmedLogin),
		errors.Is(err, accounts.ErrLastSystemAdmin), errors.Is(err, org.ErrManagerCycle),
		errors.Is(err, org.ErrLastSystemAdmin), errors.Is(err, org.ErrStillMember), errors.Is(err, agents.ErrWorkspaceFull):
		writeErr(w, http.StatusConflict, err.Error())
	default:
		writeErr(w, http.StatusInternalServerError, err.Error())
	}
}

// --- Session auth (builtin: cookie + hash in Postgres) ---

type ctxKey string

const principalKey ctxKey = "principal"

func principalFrom(r *http.Request) identity.Principal {
	p, _ := r.Context().Value(principalKey).(identity.Principal)
	return p
}

func hashToken(tok string) string {
	sum := sha256.Sum256([]byte(tok))
	return hex.EncodeToString(sum[:])
}

// authUnavailable answers a request whose key or session could not be looked up
// (#877). Not a 401: that says the credential is void, and a client acts on it
// — the app asks to be paired again — while nothing but a wait is needed. No
// request gets through either way.
func (s *Server) authUnavailable(w http.ResponseWriter, r *http.Request, err error) {
	if s.Log != nil && r.Context().Err() == nil {
		s.Log.Error("auth: credential lookup failed", "err", err)
	}
	w.Header().Set("Retry-After", "5")
	writeErr(w, http.StatusServiceUnavailable, "sign-in state cannot be checked right now")
}

func (s *Server) auth(next http.HandlerFunc) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if p, ok := r.Context().Value(insideKey).(identity.Principal); ok {
			if h, ok := r.Context().Value(akteurKey).(*akteurHalter); ok {
				h.p = p
			}
			next(w, r.WithContext(context.WithValue(r.Context(), principalKey, p)))
			return
		}
		// An API key comes first: whoever sends one means it, and a stale
		// cookie in the same client must not quietly take its place.
		if token, ok := bearerToken(r); ok {
			p, _, err := s.apiKeys().Principal(r.Context(), hashToken(token))
			if err != nil && !errors.Is(err, errAPIKeyAuth) {
				s.authUnavailable(w, r, err)
				return
			}
			if err != nil || !s.permittedPrincipal(r, p) {
				writeErr(w, http.StatusUnauthorized, "api key invalid or expired")
				return
			}
			p = s.workspaceSeat(r.Context(), p)
			if h, ok := r.Context().Value(akteurKey).(*akteurHalter); ok {
				h.p = p
			}
			if !scopeAllows(p.KeyScope, r.Pattern) {
				writeErr(w, http.StatusForbidden, "this API key is for handing over work to agents only")
				return
			}
			next(w, r.WithContext(context.WithValue(r.Context(), principalKey, p)))
			return
		}
		cookie, err := r.Cookie("covey_session")
		if err != nil {
			writeErr(w, http.StatusUnauthorized, "not signed in")
			return
		}
		p, expires, err := s.sessions().Principal(r.Context(), hashToken(cookie.Value))
		if err == nil && p.Personal && !s.Settings.PersonalOn(r.Context()) {
			// Switched off while somebody was in theirs: on to their company.
			if seat, serr := s.sessions().StartSeat(r.Context(), p.AccountID, false); serr == nil && seat != uuid.Nil &&
				s.sessions().moveSeat(r.Context(), hashToken(cookie.Value), seat) == nil {
				p, expires, err = s.sessions().Principal(r.Context(), hashToken(cookie.Value))
			}
		}
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			s.authUnavailable(w, r, err)
			return
		}
		if err != nil || !s.permittedPrincipal(r, p) || (s.AuthMode.domain != "" && !recoveryRequest(r) && !strings.HasPrefix(cookie.Value, "oidc.")) {
			writeErr(w, http.StatusUnauthorized, "session expired")
			return
		}
		if p = s.workspaceSeat(r.Context(), p); p.Inspecting && !inspectorMay(r) {
			writeErr(w, http.StatusForbidden, "this workspace is somebody else's: you may read it, not change it")
			return
		}
		// Sliding session: whoever is working here keeps their session. The
		// renewal only happens in the second half of the lifetime — otherwise
		// every request would write to the database, and an interface that
		// polls does a few of those per minute.
		if time.Until(expires) < s.SessionTTL/2 {
			if err := s.sessions().Renew(r.Context(), hashToken(cookie.Value), time.Now().Add(s.SessionTTL)); err == nil {
				// The cookie carries the same lifetime: a session extended only
				// in the database would still be dropped by the browser.
				s.setSessionCookie(w, cookie.Value, int(s.SessionTTL.Seconds()))
			}
		}
		// And note that somebody is here (#315). Same reasoning as the sliding
		// session one line up: the interface polls, so writing on every request
		// would be several writes per second per person for a value whose
		// resolution is minutes.
		s.gesehen(r.Context(), p.ID)
		// Report the actor back to the audit middleware on top of that: it sits
		// further out and does not see the context we create here.
		if h, ok := r.Context().Value(akteurKey).(*akteurHalter); ok {
			h.p = p
		}
		next(w, r.WithContext(context.WithValue(r.Context(), principalKey, p)))
	})
}

// gesehen records presence for a seat, at most once a minute per seat and per
// process.
//
// Two throttles, and both are needed. The one here keeps the statement from
// being sent at all; the one in the SQL (org.Store.Gesehen) keeps two processes
// behind a load balancer from writing twice. Without the first, a polling
// interface sends a pointless statement several times a second; without the
// second, two replicas each think they are the only one.
//
// A failure is dropped on purpose. Presence is the least important thing this
// request does, and refusing to serve a page because a timestamp could not be
// written would be the wrong trade every time.
func (s *Server) gesehen(ctx context.Context, humanID uuid.UUID) {
	if humanID == uuid.Nil {
		return
	}
	jetzt := time.Now()
	if letzte, ok := s.gesehenZuletzt.Load(humanID); ok {
		if jetzt.Sub(letzte.(time.Time)) < time.Minute {
			return
		}
	}
	s.gesehenZuletzt.Store(humanID, jetzt)
	if s.Org != nil {
		_ = s.Org.Gesehen(ctx, humanID)
	}
}

// bearerToken reads an "Authorization: Bearer covey_…" header. The prefix is
// part of the check: the daemon, the runner and the agent trigger all carry
// bearer tokens of their own on their own routes, and none of them should be
// mistaken for a human API key here.
func bearerToken(r *http.Request) (string, bool) {
	h := r.Header.Get("Authorization")
	if len(h) < 7 || !strings.EqualFold(h[:7], "Bearer ") {
		return "", false
	}
	tok := strings.TrimSpace(h[7:])
	if !strings.HasPrefix(tok, apiKeyPrefix) {
		return "", false
	}
	return tok, true
}

// sessionOnly bars an API key from the two moves with which a leaked
// credential would entrench itself: minting another key, and changing the
// password. Both need the browser session — and therefore the password.
//
// It is not a rights question and therefore not a role: the owner of the key
// may do all of this, just not with the key.
func (s *Server) sessionOnly(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if principalFrom(r).ViaAPIKey {
			writeErr(w, http.StatusForbidden,
				"an API key cannot do this — sign in in the browser (a key must not be able to mint or replace itself)")
			return
		}
		next(w, r)
	}
}

// rbac enforces the role-scoped rights (spec/09).
func (s *Server) rbac(roles []string, next http.HandlerFunc) http.Handler {
	return s.auth(func(w http.ResponseWriter, r *http.Request) {
		p := principalFrom(r)
		// Signed in, but no seat: since accounts were split off from
		// memberships (FR-002), an account can exist before its organisation
		// does. That is not a lack of RIGHTS but a lack of CONTEXT, and it
		// needs an answer of its own — otherwise the interface reads the 403
		// as "wrong password", throws the session away and sends whoever just
		// registered back to the login form they came from.
		if !p.HasOrg() {
			writeJSON(w, http.StatusConflict, map[string]string{
				"error": "no_organization",
				"hint":  "this account does not belong to an organisation yet",
			})
			return
		}
		if (p.Personal || p.Inspecting) && !workspaceRoute(r) {
			writeErr(w, http.StatusForbidden, "a personal workspace has no such setting")
			return
		}
		for _, role := range roles {
			if p.Role == role {
				if repositoryOwned[r.Pattern] && !s.configOpen(w, r) {
					return
				}
				next(w, r)
				return
			}
		}
		writeErr(w, http.StatusForbidden, "role "+p.Role+" has no rights here")
	})
}

// platformAdmin guards the instance level — everything that concerns not one
// organisation but the installation: the tenant list, the system settings, the
// waitlist codes.
//
// It hangs off auth and deliberately NOT off rbac. Two reasons, and both
// matter:
//
// The org roles answer "what may this person do INSIDE their organisation".
// org_admin is one of them, and every organisation hands it out to
// itself — using it here would mean the first self-registered tenant could
// delete all the others (FR-003, finding F). The instance level therefore sits
// on the account, where no organisation can reach it.
//
// And it must not require an organisation: whoever administers the
// installation is not necessarily a member of any of its tenants. rbac would
// turn that into a 409 "no_organization" — for the very person who is supposed
// to fix it.
func (s *Server) platformAdmin(next http.HandlerFunc) http.Handler {
	return s.auth(func(w http.ResponseWriter, r *http.Request) {
		if principalFrom(r).PlatformRole != accounts.RoleSystemAdmin {
			// 404 and not 403: whether this installation has an administration
			// at all is nobody's business who is not part of it.
			writeErr(w, http.StatusNotFound, "not found")
			return
		}
		next(w, r)
	})
}

// agentAccess (access.go) is rbac PLUS the proof that the agent from the URL
// belongs to the caller's organization, PLUS the caller's access to that agent
// (FR-004). Every route under /agents/{id}/… runs through it.
//
// The reason for a middleware instead of one line in the handler: this check
// used to be every single handler's business — and in 25 out of 67 it was
// simply forgotten. Foreign config, foreign backlog, foreign recording, foreign
// cost were readable that way, wake/kill/budget even triggerable. A boundary
// that 67 callers have to remember is no boundary; one you MUST pass through
// is.
//
// The resolved agent then lies in the context — the handlers need it anyway
// most of the time and save themselves the second query.

// taskScoped/stageScoped/pageScoped are the same pattern as agentAccess for
// the remaining objects with an id of their own. Tasks, board columns and wiki
// pages were readable and changeable from foreign organizations because the
// check was the handler's business here too — and was missing there.
//
// Deliberately three small functions instead of one generic: the question "is
// this mine?" is answered differently per object (tasks carry the organization
// themselves, columns and pages only via their agent). A generic one would have
// to untangle that again anyway.
func (s *Server) taskScoped(roles []string, rule accessRule, next http.HandlerFunc) http.Handler {
	return s.objectAccess(roles, rule, next, `SELECT agent_id FROM backlog_tasks WHERE id=$1 AND org_id=$2`)
}

func (s *Server) stageScoped(roles []string, rule accessRule, next http.HandlerFunc) http.Handler {
	return s.objectAccess(roles, rule, next, `SELECT st.agent_id FROM agent_stages st JOIN agents a ON a.id = st.agent_id
		WHERE st.id=$1 AND a.org_id=$2`)
}

func (s *Server) pageScoped(roles []string, rule accessRule, next http.HandlerFunc) http.Handler {
	return s.objectAccess(roles, rule, next, `SELECT p.agent_id FROM wiki_pages p JOIN agents a ON a.id = p.agent_id
		WHERE p.id=$1 AND a.org_id=$2`)
}

// objectAccess is the shared body: id from the path, the agent the object
// hangs off (agentOf selects it for an id and an organisation), and that
// agent's access (FR-004) — otherwise "not found", never "forbidden" for an
// object the seat may not know of, because its existence is itself already a
// disclosure.
func (s *Server) objectAccess(roles []string, rule accessRule, next http.HandlerFunc, agentOf string) http.Handler {
	return s.rbac(roles, func(w http.ResponseWriter, r *http.Request) {
		id, err := uuid.Parse(r.PathValue("id"))
		if err != nil {
			writeErr(w, http.StatusBadRequest, "invalid id")
			return
		}
		p := principalFrom(r)
		var agentID uuid.UUID
		if err := s.Pool.QueryRow(r.Context(), agentOf, id, p.OrgID).Scan(&agentID); err != nil {
			writeErr(w, http.StatusNotFound, "not found")
			return
		}
		agent, err := s.Registry.Get(r.Context(), agentID)
		if err != nil || agent.OrgID != p.OrgID {
			writeErr(w, http.StatusNotFound, "not found")
			return
		}
		acc, m, err := s.accessStore().For(r.Context(), p.OrgID, p.ID, p.Role, agentID)
		if err != nil {
			writeErr(w, http.StatusInternalServerError, "access cannot be checked")
			return
		}
		if acc.Level < access.Meta {
			writeErr(w, http.StatusNotFound, "not found")
			return
		}
		if !rule.allows(acc, m, p, agent) {
			writeErr(w, http.StatusForbidden, "your access to this agent does not allow this")
			return
		}
		ctx := context.WithValue(r.Context(), agentKey, agent)
		ctx = context.WithValue(ctx, accessKey, agentAccessCtx{acc: acc, model: m})
		next(w, r.WithContext(ctx))
	})
}

// agentKey carries the checked agent through the context.
const agentKey ctxKey = "agent"

// agentFrom returns the agent checked by agentAccess. Valid only in handlers
// that are hooked in via agentAccess or one of the *Scoped object routes.
func agentFrom(r *http.Request) agents.Agent {
	a, _ := r.Context().Value(agentKey).(agents.Agent)
	return a
}

func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	if s.AuthMode.domain != "" && !recoveryRequest(r) {
		writeSSORequired(w)
		return
	}
	var in struct {
		Email    string `json:"email"`
		Password string `json:"password"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	if s.AuthMode.domain != "" && !s.recoveryEmail(in.Email) {
		writeSSORequired(w)
		return
	}
	now := time.Now()
	key := s.loginKey(r, in.Email)
	if s.loginLimiter.blocked(key, now) {
		writeErr(w, http.StatusTooManyRequests, "too many failed attempts — please try again later")
		return
	}
	// An address whose organisation requires single sign-on has no password
	// to try (#723). Said plainly rather than as "invalid credentials": the
	// sign-in page shows the same through discovery anyway, and a person
	// typing a password that was taken away should learn where to go.
	if s.passwordRefused(r.Context(), in.Email) {
		writeSSORequired(w)
		return
	}
	p, err := s.Identity.AuthenticateHuman(r.Context(), identity.Credentials{Email: in.Email, Password: in.Password})
	if err != nil || !s.permittedPrincipal(r, p) {
		s.loginLimiter.fail(key, now)
		writeErr(w, http.StatusUnauthorized, "invalid credentials")
		return
	}
	s.loginLimiter.reset(key)
	seat := s.startSeat(r, p)
	buf := make([]byte, 32)
	rand.Read(buf)
	token := hex.EncodeToString(buf)
	if err := s.sessions().Create(r.Context(), hashToken(token), p.AccountID, seat, time.Now().Add(s.SessionTTL)); err != nil {
		mapErr(w, err)
		return
	}
	s.setSessionCookie(w, token, int(s.SessionTTL.Seconds()))
	writeJSON(w, http.StatusOK, p)
}

// setSessionCookie writes the session cookie — at sign-in, at every renewal and
// (with maxAge -1) at sign-out. One place, because the flags belong together:
// three copies of them are three chances to lose one.
//
// SameSite=Strict instead of Lax: covey is an administration tool you navigate
// into — there are no deep links from foreign pages that would need any
// consideration. Lax sends the cookie along on every top-level navigation from
// outside; Strict does not, and thereby takes the whole class of attacks that
// begin with a click on a foreign link out of play.
func (s *Server) setSessionCookie(w http.ResponseWriter, token string, maxAge int) {
	http.SetCookie(w, &http.Cookie{Name: "covey_session", Value: token, Path: "/",
		HttpOnly: true, Secure: s.CookieSecure, SameSite: http.SameSiteStrictMode, MaxAge: maxAge})
}

func (s *Server) handleLogout(w http.ResponseWriter, r *http.Request) {
	if cookie, err := r.Cookie("covey_session"); err == nil {
		_ = s.sessions().Delete(r.Context(), hashToken(cookie.Value))
	}
	s.setSessionCookie(w, "", -1)
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// manageRoles may change agents and hand them work — create a task, send a
// message, answer a parked one. One list for the routes and for /auth/me's
// CanWrite, so what the app offers and what the server allows cannot drift
// apart (#339).
var manageRoles = []string{identity.RoleOrgAdmin, identity.RoleAgentOwner}

func (s *Server) handleMe(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	// The photo travels with the answer (#377), so the account button shows
	// it without a second request.
	var photo *uuid.UUID
	if p.HasOrg() && s.Org != nil {
		if h, err := s.Org.GetHuman(r.Context(), p.OrgID, p.ID); err == nil {
			photo = h.PhotoID
		}
	}
	// How much of an agent's work the person wants to see (#931): the
	// account's, empty until somebody chose. The conversations may have a
	// choice of their own (#960).
	var level, chatLevel string
	if err := s.Pool.QueryRow(r.Context(), `SELECT level, chat_level FROM accounts WHERE id=$1`, p.AccountID).Scan(&level, &chatLevel); err != nil &&
		!errors.Is(err, pgx.ErrNoRows) {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, struct {
		identity.Principal
		Level     string
		ChatLevel string
		// TeamSurface: the seat has conversations — every seat in an
		// organisation (#944). It was a switch once; the apps in use read it.
		TeamSurface bool
		// CanWrite: this seat's role may hand over work by hand, answer any
		// parked task and hire (#339).
		CanWrite bool
		// CanChat: the seat may write in conversations (#440) — every seat;
		// which agents it reaches directly is GET /me/reachable-agents.
		CanChat bool
		PhotoID *uuid.UUID `json:",omitempty"`
	}{p, level, chatLevel, p.HasOrg(), slices.Contains(manageRoles, p.Role), p.HasOrg(), photo})
}

func parseID(r *http.Request) (uuid.UUID, error) {
	return uuid.Parse(r.PathValue("id"))
}
