// Package config loads the process configuration from ENV (12-factor).
package config

import (
	"fmt"
	"net/netip"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	"covey/internal/engines"
	"covey/internal/sandbox"
)

type Config struct {
	// DatabaseURL is the Postgres DSN, e.g. postgres://covey:covey@localhost:5433/covey
	DatabaseURL string
	// ListenAddr is the binary's HTTP bind address (API + embedded frontend).
	ListenAddr string
	// PublicURL is the control plane's base URL as reachable from sandboxes.
	//
	// CAUTION, this is an operational address, not a marketing address: it is
	// what COVEY_WS_URL is built from, the URL every sandbox uses to connect
	// back (cmd/covey/main.go). With the docker provider a loopback host is
	// rewritten to host.docker.internal — a public name is not. Whoever puts
	// the website's domain here sends every sandbox back over the open
	// network, where the egress allowlist stops it; the agents then fail with
	// "daemon did not connect".
	// The address of the public website is SiteURL.
	PublicURL string

	// SiteURL is the address under which the public website is reachable —
	// the basis for canonical, hreflang, sitemap.xml and robots.txt.
	// Empty (the default) means: derive it from the request (Host +
	// X-Forwarded-Proto), which does the right thing behind a properly
	// configured reverse proxy. Set it only when the proxy does not pass the
	// origin through.
	SiteURL string
	// TrustedProxies are the addresses whose X-Forwarded-For may be believed —
	// COVEY_TRUSTED_PROXIES, comma-separated as CIDR or single address,
	// "private" as shorthand for loopback and the private ranges (the usual
	// case: a proxy in the same docker network, whose address is assigned
	// dynamically).
	//
	// Empty (the default) means: trust nobody, the peer address counts. That is
	// right for an instance reachable directly — the header is written by the
	// sender, so a spoofed one would let every attacker pick their own
	// rate-limit bucket. Behind a proxy it is wrong in the other direction:
	// every request then carries the proxy's address, and one shared bucket
	// throttles everybody at once (internal/httpapi/ratelimit.go).
	TrustedProxies []netip.Prefix

	// App links (#333): what lets iOS and Android open the covey app for
	// /pair and /team/<id> on this host instead of the browser. Both are
	// properties of whoever SHIPS the app — the Apple team, the signing
	// certificate — not of an installation, so they are empty by default and
	// /.well-known answers 404. app.covey.work sets them; a self-hosted
	// instance has no reason to.
	//
	// AppleAppID is "<TEAM ID>.<bundle id>" (COVEY_APPLE_APP_ID).
	AppleAppID string
	// AndroidAppPackage is the app's package name (COVEY_ANDROID_APP_PACKAGE,
	// default work.covey.covey_mobile), AndroidCertSHA256 the SHA-256
	// fingerprints of its signing certificates, comma-separated
	// (COVEY_ANDROID_CERT_SHA256). Without a fingerprint nothing is served.
	AndroidAppPackage string
	AndroidCertSHA256 []string

	// SpeechModel is the default model the instance hands the apps for
	// on-device speech recognition (#348, #366): parakeet, sensevoice or off
	// (COVEY_SPEECH_MODEL, default parakeet). It is fetched once from pinned
	// addresses into DataDir/models/<name> and verified against pinned
	// digests; an installation without internet access places the files
	// there itself.
	SpeechModel string
	// SpeechModels are the further models a person may pick in the app
	// (COVEY_SPEECH_MODELS, comma-separated, default parakeet,sensevoice).
	// Each is fetched the first time somebody picks it (#351).
	SpeechModels []string

	// CookieSecure sets the Secure flag on the session cookie (delivered over
	// HTTPS only). Default: derived automatically from the PublicURL scheme
	// (https → true), overridable via COVEY_COOKIE_SECURE.
	CookieSecure bool
	// MasterKeyHex is the 32-byte AES key (hex) of the built-in SecretStore.
	MasterKeyHex string
	// IdentityProvider selects the implementation: builtin | oidc (post-MVP).
	IdentityProvider string
	// SecretStore selects the implementation: builtin | vault (post-MVP).
	SecretStore string
	// SandboxProvider selects the data plane: docker (container) | e2b (post-MVP).
	SandboxProvider string
	// DataDir holds the persistent sandbox homes (docker provider).
	DataDir string
	// SandboxMemory is the memory limit of one sandbox in docker's notation
	// ("4g"), empty = none (COVEY_SANDBOX_MEMORY, docker provider).
	SandboxMemory string
	// SandboxCPUs is the CPU ceiling of one sandbox in cores ("2", "1.5"),
	// empty = none (COVEY_SANDBOX_CPUS). SandboxCPUShares is its weight under
	// contention, empty = docker's 1024 (COVEY_SANDBOX_CPU_SHARES). Docker
	// provider, built-in runner; a remote runner reads both on its own host.
	SandboxCPUs      string
	SandboxCPUShares string
	// SandboxImage is the image of the default profile and at the same time the
	// default for agents that name no workplace of their own. Derived from
	// SandboxImages — not read separately.
	SandboxImage string
	// HomeStore switches the central home store on (default on): after every
	// job an agent's home goes into it as a whole and is materialised from it
	// on wake (spec/16). Off = homes stay directories on the runner, without
	// snapshots, without rollback — and unrecoverable when lost.
	//
	// The store holds what the runner also has on disk. With a single agent
	// that is close to a doubling; from the second developer agent onwards the
	// deduplication of the toolchain caches turns it into a saving.
	HomeStore bool
	// BlobStore selects where the home store's blocks live: "builtin" (a
	// directory next to data/homes — the default, and no extra operational
	// surface) or "s3" (an S3-compatible object store, when durability,
	// replication or separation from the control plane's disk is wanted).
	//
	// S3-compatible and not "AWS S3": the protocol is the common denominator of
	// Hetzner Object Storage, Garage, MinIO, Ceph RadosGW and SeaweedFS.
	BlobStore string
	// S3Endpoint/S3Bucket/S3Prefix and the credentials apply with
	// COVEY_BLOB_STORE=s3.
	S3Endpoint  string
	S3Bucket    string
	S3Prefix    string
	S3Region    string
	S3AccessKey string
	S3SecretKey string
	// S3PathStyle addresses the bucket in the path instead of in the host name.
	// On by default: it is what the self-hosted servers speak without a
	// wildcard certificate, and those are what this is mostly pointed at.
	S3PathStyle bool
	// HomeExcludes are paths left out of the sync (comma-separated). Their role
	// is a cost question, not a prerequisite for correctness — but "empty" was
	// the wrong default for it: a measured home carried 19.1 GB into the store,
	// among it __pycache__, .dartServer and an apt tree the agent had built by
	// hand, all of it walked on every wake and written back after every run.
	//
	// The default is now the scrap class (DefaultHomeExcludes): paths that
	// nothing but the tool reading them recreates, so leaving them out costs
	// nothing at all. Package caches are deliberately NOT in it — see there.
	// COVEY_HOME_EXCLUDES replaces the list, and an explicit "none" switches it
	// off entirely.
	HomeExcludes []string
	// SandboxImages maps every profile of the catalogue (internal/sandbox) to
	// the image this instance uses for it — the default from the catalogue, or
	// the override from COVEY_SANDBOX_IMAGE_<PROFILE>. The image hangs off the
	// agent (spec/16): a mail agent no longer carries a developer agent's JVM.
	//
	// It is a map and no longer a field per profile, because a field per
	// profile is a list that has to be extended in four places — which is the
	// reason the catalogue exists.
	SandboxImages map[string]string
	// SandboxImageEnv are only the explicit overrides from the environment.
	// They are what wins over the catalogue (spec/16) — the rest of
	// SandboxImages is default, and a default must not beat a published one.
	SandboxImageEnv map[string]string
	// SandboxStartTimeout bounds one sandbox start. Generous by default (see
	// runner.defaultStartTimeout): the first start on a host without the image
	// is a multi-gigabyte pull, and a runner that is dead is caught by the
	// heartbeat within 90 seconds anyway. 0 = the built-in default.
	SandboxStartTimeout time.Duration
	// RunnerDownloadBase is where a runner fetches its binary from when the
	// interface tells it to update itself. Empty = the releases of the public
	// repository, the same place install.sh takes it from. Set it for an
	// installation that does not reach GitHub, or one that publishes builds of
	// its own: the directory has to hold SHA256SUMS and the archives named as
	// the release workflow names them.
	RunnerDownloadBase string
	// SandboxCatalogURL is where the published workplaces are listed: which
	// image belongs to which covey version, pinned by digest. Empty switches
	// the catalogue off; then the compiled defaults and the environment stand.
	SandboxCatalogURL string
	// EngineCatalogURL is where the published engines are listed: which runtime
	// binary to install on a host, pinned by digest (spec/26). Default is the
	// project's own document, derived from the source address. An empty result
	// there (a source outside GitHub) switches the mechanism off — then the
	// workplace image carries the engine and the operator's own variable stands,
	// which is the state before this existed. Whoever wants none on a GitHub
	// build points the variable at a document that names nothing; a `file://`
	// address is one case with the http ones and reaches no network.
	EngineCatalogURL string
	// HSTS: how far the HTTPS promise reaches — "basic" (this host),
	// "subdomains", or "off" when the terminating proxy sets the header
	// itself. Default basic; see httpapi.Server.HSTS for why (#132).
	HSTS string
	// WebhookSecrets verify signatures of incoming target-system webhooks:
	// COVEY_<SYSTEM>_WEBHOOK_SECRET → entry under the lowercased system name
	// (e.g. COVEY_ZAMMAD_WEBHOOK_SECRET → "zammad").
	WebhookSecrets map[string]string
	// GitHubApp is the platform's shared GitHub App (COVEY_GITHUB_APP_*):
	// organisations connect it with one click instead of storing a token.
	// Empty ID: not offered; organisations can still create an App of their
	// own through the manifest flow.
	GitHubApp GitHubAppConfig
	// UnsignedWebhooks names the target systems whose webhooks are accepted
	// without any secret (COVEY_UNSIGNED_WEBHOOKS, comma-separated, e.g.
	// "zammad,teams") — for local demo doubles that cannot sign. Without it a
	// webhook with no secret configured is refused (#690).
	UnsignedWebhooks map[string]bool
	// TickInterval is the dispatch loop's periodic "anything to do?" impulse.
	TickInterval time.Duration

	// DreamAt is the local time ("03:00") from which agents tidy up their
	// memory at night. Empty or "off" disables the nightly run — every dream
	// costs an LLM call, and whoever does not want that should be able to turn
	// it off without stripping the feature from the binary.
	DreamAt string
	// SessionTTL for human logins (COVEY_SESSION_TTL, default 7 days). The
	// session slides: every request in the second half of that window pushes
	// the end back, so only an UNUSED session runs out. A fixed, short lifetime
	// bought nothing here — it logged people out in the middle of their work,
	// and what protects an unattended browser is the screen lock, not an hour
	// count in the control plane.
	SessionTTL time.Duration
	// DaemonTokenTTL for the short-lived sandbox daemon JWTs.
	DaemonTokenTTL time.Duration
	// BoardRetention is the age at which the control plane archives (does not
	// delete) a terminal task on its own and clears away the agent column left
	// empty by it — so the board tidies itself up without anyone's help.
	// COVEY_BOARD_RETENTION (default 24h); a negative duration disables the
	// cleanup and lets the board grow.
	BoardRetention time.Duration
	// TidyHomeAboveBytes: above this home size the platform asks the agent to
	// tidy up (COVEY_HOME_TIDY_ABOVE_GB, 0 = not by size). A request and not a
	// sweep: what is scratch and what is memory only the one who made it knows.
	// An explicit 0 arrives as -1 — see offWhenZero.
	TidyHomeAboveBytes int64
	// TidyHomeAboveEntries: above this many entries directly in the home the
	// platform asks as well (COVEY_HOME_TIDY_ABOVE_ENTRIES, default 200, 0 = not
	// by count). A home can be a heap without being large (#272).
	TidyHomeAboveEntries int
	// EgressEnforce enables the egress allowlist proxy (docker provider only):
	// sandbox traffic then goes through a proxy that only lets allowlist hosts pass.
	// On by default (#445): the guard-rail documentation names egress as one of
	// the limits covey holds outside the prompt, and a limit an operator has to
	// remember to switch on is one the quickstart installation does not have.
	// COVEY_EGRESS_ENFORCE=false keeps the old, open behaviour explicitly.
	EgressEnforce bool
	// EgressListenAddr is where the cooperative proxy (inside this process)
	// binds. Empty = a free port, which is right when covey runs directly on
	// the host. Inside a container the sandboxes, as sibling containers, reach
	// it only through a published port — so docker-compose fixes it
	// (":8495") and publishes the same number. The port the proxy binds is the
	// port the sandbox dials on host.docker.internal, so host and container
	// side have to match. COVEY_EGRESS_LISTEN_ADDR.
	EgressListenAddr string
	// EgressAllow are additional permitted egress hosts (target systems such as
	// the Zammad host), on top of the permanently allowed Anthropic hosts.
	// COVEY_EGRESS_ALLOW="helpdesk.example.com,*.internal.example.com".
	EgressAllow []string
	// BuiltinRunner says whether this control plane may carry sandboxes itself
	// when no registered runner fits: "auto" (the default) lets it step in and
	// says so in the log, "off" never runs a sandbox here.
	//
	// It exists because the rule that a registered runner switches the built-in
	// one off cost covey.work its whole data plane: the remote host did not
	// hold the workplace image, and every wake failed for half an hour while
	// the machine that did stood idle. An operator who really wants the compute
	// off this machine says so here, instead of it following silently from the
	// existence of another host.
	BuiltinRunner string

	// EgressIsolation selects how strongly egress is enforced (docker provider):
	// "proxy" (default, cooperative via HTTP_PROXY) | "network" (hard: sandbox on
	// an internal network without internet, the proxy container as the only exit).
	// Only "network" stops a sandbox from sending data elsewhere: in "proxy" the
	// sandbox is told to use the proxy, and nothing prevents a direct connection.
	EgressIsolation string
	// EgressProxyImage is what the proxy container of "network" runs. Empty is
	// covey-egress:latest; covey's own image does as well (#1011).
	EgressProxyImage string
	// EgressProxyAddr is the bind address of the standalone egress proxy
	// (subcommand `covey egress-proxy`, a container in network mode).
	EgressProxyAddr string
	// ControlURL is the control plane's address as seen by the standalone
	// egress proxy, and RunnerToken is the token of the runner it belongs to.
	// Together they replace the database URL the proxy used to be given: it is
	// an enforcement point, not a database client, and on a remote runner the
	// old construction would mean handing the Postgres credentials to every
	// host that runs sandboxes (spec/16, "Trust boundary").
	ControlURL  string
	RunnerToken string
	// CardProvider issues the cards agents pay with (COVEY_CARD_PROVIDER,
	// #983). Empty: nothing is bought. "trial": test cards that pay nowhere.
	CardProvider string
	// RequestLog enables the request log (on by default): the HTTP requests at
	// the platform's edges — incoming webhooks and outgoing target-system
	// calls — end up in the request_log table and can be inspected under
	// Technology → Traffic. COVEY_REQUEST_LOG=false turns it off.
	RequestLog bool
	// RequestLogBodies stores the (truncated, redacted) request/response
	// bodies in addition to the metadata. On by default — without them,
	// debugging a target-system API is usually worthless. Whoever does not
	// want payloads (chat messages, ticket texts) in the diagnostics table
	// sets COVEY_REQUEST_LOG_BODIES=false.
	RequestLogBodies bool
	// RequestLogRetention is the age at which log entries disappear
	// (COVEY_REQUEST_LOG_RETENTION, default 72h). A hard row cap in the store
	// applies on top of it.
	RequestLogRetention time.Duration
	// ActivityRetention is how long a person's activity log is kept (#363,
	// COVEY_ACTIVITY_RETENTION, default 14 days); older sessions are deleted
	// as new ones arrive.
	ActivityRetention time.Duration
	// ReviewRefresh is how often at most a daily review is written again by
	// itself when new activity for its day arrives (#369,
	// COVEY_REVIEW_REFRESH, default 30m; 0 switches it off).
	ReviewRefresh time.Duration

	// Push notifications (#379, #431) are configured under the installation
	// administration; these are the defaults for an installation configured
	// as code, and a value set there wins. FCMCredentialsFile
	// (COVEY_FCM_CREDENTIALS_FILE) is the service account JSON of the app's
	// Firebase project: with it the instance sends itself. Without it it hands
	// notifications to a relay (COVEY_PUSH_RELAY, empty for the public
	// instance, "off" for none). PushRelayAccept (COVEY_PUSH_RELAY_ACCEPT)
	// makes an instance with an account a relay for others.
	FCMCredentialsFile string
	PushRelay          string
	PushRelayAccept    bool
	// WikiCleanup is the schedule of the platform-wide wiki cleanup heartbeat:
	// empty = off. Otherwise "HH:MM" (daily, server time) or a Go duration such
	// as "24h" (interval). From it the control plane creates a recurring
	// backlog task for every agent in which the agent maintains its wiki (merge
	// duplicates, fix dead links). Overridable per agent via HEARTBEAT.md.
	// COVEY_WIKI_CLEANUP.
	WikiCleanup string
	// EmbeddingProvider selects the embedding behind wiki retrieval:
	// "builtin" (hash, offline, lexical only — default), "ollama" (self-hosted,
	// no key) or the third-party services "voyage"/"openai", which need
	// EmbeddingAPIKey. Switching re-embeds the existing corpus in the
	// background. COVEY_EMBEDDING_PROVIDER.
	EmbeddingProvider string
	// EmbeddingModel overrides the provider's default model.
	// COVEY_EMBEDDING_MODEL.
	EmbeddingModel string
	// EmbeddingAPIKey is the provider's key. COVEY_EMBEDDING_API_KEY.
	EmbeddingAPIKey string
	// EmbeddingURL overrides the endpoint (proxy, Azure, compatible services).
	// COVEY_EMBEDDING_URL.
	EmbeddingURL string
	// RuntimeTools is the runs' built-in tool scope (COVEY_RUNTIME_TOOLS,
	// comma-separated). Empty = daemon.DefaultAllowedTools, which is the
	// measured default: it takes the runtime's built-in set down from 20.811 to
	// 11.045 prompt tokens, and the prompt is read afresh on every turn.
	//
	// It is worth setting where an agent needs a built-in tool the default does
	// not carry — the entry has to be added, not just permitted, otherwise the
	// tool does not exist for the run at all. MCP tools (the action proxy) are
	// not affected; they reach the run through their own route.
	RuntimeTools []string

	// MarketplaceURL is the plugin catalogue the store offers target systems
	// from (COVEY_MARKETPLACE_URL, spec/22). One plain GET of one JSON file —
	// no API, no token, no clone — so the same setting works against GitHub
	// raw, GitLab raw, an internal web server or a file:// path.
	//
	// This is deliberately an instance setting and not an organization one: an
	// organization installs from what it is offered, the operator decides what
	// that is.
	//
	// Empty switches the marketplace off; the store then shows what it always
	// did — the compiled built-ins and whatever was uploaded by hand.
	MarketplaceURL string
}

// DefaultMarketplaceURL is the official catalogue (spec/22). It is a default,
// not a fixture: whoever points COVEY_MARKETPLACE_URL somewhere else gets that
// catalogue and nothing from here, which is also how internal, non-public
// plugins are distributed inside a company.
const DefaultMarketplaceURL = "https://raw.githubusercontent.com/benjaminLedel/covey-plugins/main/catalog.json"

func FromEnv() (Config, error) {
	c := Config{
		DatabaseURL:        getenv("COVEY_DATABASE_URL", "postgres://covey:covey@localhost:5433/covey?sslmode=disable"),
		ListenAddr:         getenv("COVEY_LISTEN_ADDR", ":8494"),
		PublicURL:          getenv("COVEY_PUBLIC_URL", "http://localhost:8494"),
		SiteURL:            os.Getenv("COVEY_SITE_URL"),
		AppleAppID:         strings.TrimSpace(os.Getenv("COVEY_APPLE_APP_ID")),
		AndroidAppPackage:  getenv("COVEY_ANDROID_APP_PACKAGE", "work.covey.covey_mobile"),
		AndroidCertSHA256:  splitList(os.Getenv("COVEY_ANDROID_CERT_SHA256")),
		MasterKeyHex:       os.Getenv("COVEY_MASTER_KEY"),
		IdentityProvider:   getenv("COVEY_IDENTITY_PROVIDER", "builtin"),
		SecretStore:        getenv("COVEY_SECRET_STORE", "builtin"),
		CardProvider:       os.Getenv("COVEY_CARD_PROVIDER"),
		SandboxProvider:    getenv("COVEY_SANDBOX_PROVIDER", "docker"),
		DataDir:            getenv("COVEY_DATA_DIR", "./data"),
		SandboxMemory:      strings.TrimSpace(os.Getenv("COVEY_SANDBOX_MEMORY")),
		SandboxCPUs:        strings.TrimSpace(os.Getenv("COVEY_SANDBOX_CPUS")),
		SandboxCPUShares:   strings.TrimSpace(os.Getenv("COVEY_SANDBOX_CPU_SHARES")),
		SpeechModel:        strings.TrimSpace(getenv("COVEY_SPEECH_MODEL", "parakeet")),
		SpeechModels:       splitList(getenv("COVEY_SPEECH_MODELS", "parakeet,sensevoice")),
		SandboxImageEnv:    sandboxImageEnv(),
		RunnerDownloadBase: getenv("COVEY_RUNNER_DOWNLOAD_BASE", ""),
		SandboxCatalogURL:  getenv("COVEY_SANDBOX_CATALOG_URL", sandbox.DefaultCatalogURL()),
		// The same idiom as the workplace catalogue above: derived from the
		// source address, so whoever publishes their own engines carries their
		// own catalogue, and an empty result (a source outside GitHub) switches
		// the mechanism off — the state before this existed. What used to argue
		// for the empty default, that no document stood behind the address, is
		// answered by publishing one; a missing document is the quiet case the
		// fetch already has, not a wake that fails.
		EngineCatalogURL: getenv("COVEY_ENGINE_CATALOG_URL", engines.DefaultCatalogURL()),
		HSTS:             getenv("COVEY_HSTS", "basic"),
		// 0 leaves the pool its own default — a second number here would be a
		// second truth, and exactly that has bitten twice today.
		SandboxStartTimeout:  getenvDuration("COVEY_SANDBOX_START_TIMEOUT", 0),
		HomeStore:            getenvBool("COVEY_HOME_STORE", true),
		HomeExcludes:         homeExcludes(os.Getenv("COVEY_HOME_EXCLUDES")),
		BlobStore:            getenv("COVEY_BLOB_STORE", "builtin"),
		S3Endpoint:           getenv("COVEY_S3_ENDPOINT", ""),
		S3Bucket:             getenv("COVEY_S3_BUCKET", ""),
		S3Prefix:             getenv("COVEY_S3_PREFIX", ""),
		S3Region:             getenv("COVEY_S3_REGION", ""),
		S3AccessKey:          getenv("COVEY_S3_ACCESS_KEY", ""),
		S3SecretKey:          getenv("COVEY_S3_SECRET_KEY", ""),
		S3PathStyle:          getenvBool("COVEY_S3_PATH_STYLE", true),
		WebhookSecrets:       webhookSecretsFromEnv(),
		GitHubApp:            gitHubAppFromEnv(),
		UnsignedWebhooks:     unsignedWebhooksFromEnv(),
		TickInterval:         getenvDuration("COVEY_TICK_INTERVAL", 30*time.Second),
		DreamAt:              getenv("COVEY_DREAM_AT", "03:00"),
		SessionTTL:           getenvDuration("COVEY_SESSION_TTL", 7*24*time.Hour),
		DaemonTokenTTL:       getenvDuration("COVEY_DAEMON_TOKEN_TTL", 15*time.Minute),
		BoardRetention:       getenvDuration("COVEY_BOARD_RETENTION", 24*time.Hour),
		TidyHomeAboveBytes:   offWhenZero(int64(getenvInt("COVEY_HOME_TIDY_ABOVE_GB", 5)) << 30),
		TidyHomeAboveEntries: int(offWhenZero(int64(getenvInt("COVEY_HOME_TIDY_ABOVE_ENTRIES", 200)))),
		EgressEnforce:        getenvBool("COVEY_EGRESS_ENFORCE", true),
		EgressListenAddr:     getenv("COVEY_EGRESS_LISTEN_ADDR", ""),
		EgressAllow:          splitList(os.Getenv("COVEY_EGRESS_ALLOW")),
		BuiltinRunner:        getenv("COVEY_BUILTIN_RUNNER", "auto"),
		EgressIsolation:      getenv("COVEY_EGRESS_ISOLATION", "proxy"),
		EgressProxyImage:     getenv("COVEY_EGRESS_PROXY_IMAGE", ""),
		EgressProxyAddr:      getenv("COVEY_EGRESS_PROXY_ADDR", ":8888"),
		ControlURL:           getenv("COVEY_CONTROL_URL", ""),
		RunnerToken:          getenv("COVEY_RUNNER_TOKEN", ""),
		WikiCleanup:          strings.TrimSpace(os.Getenv("COVEY_WIKI_CLEANUP")),
		RuntimeTools:         splitList(os.Getenv("COVEY_RUNTIME_TOOLS")),
		MarketplaceURL:       getenv("COVEY_MARKETPLACE_URL", DefaultMarketplaceURL),

		EmbeddingProvider: getenv("COVEY_EMBEDDING_PROVIDER", "builtin"),
		EmbeddingModel:    strings.TrimSpace(os.Getenv("COVEY_EMBEDDING_MODEL")),
		EmbeddingAPIKey:   strings.TrimSpace(os.Getenv("COVEY_EMBEDDING_API_KEY")),
		EmbeddingURL:      strings.TrimSpace(os.Getenv("COVEY_EMBEDDING_URL")),

		RequestLog:          getenvBool("COVEY_REQUEST_LOG", true),
		RequestLogBodies:    getenvBool("COVEY_REQUEST_LOG_BODIES", true),
		RequestLogRetention: getenvDuration("COVEY_REQUEST_LOG_RETENTION", 72*time.Hour),
		ActivityRetention:   getenvDuration("COVEY_ACTIVITY_RETENTION", 14*24*time.Hour),
		ReviewRefresh:       getenvDuration("COVEY_REVIEW_REFRESH", 30*time.Minute),
		FCMCredentialsFile:  getenv("COVEY_FCM_CREDENTIALS_FILE", ""),
		PushRelay:           getenv("COVEY_PUSH_RELAY", ""),
		PushRelayAccept:     getenvBool("COVEY_PUSH_RELAY_ACCEPT", false),
	}
	// The resolved map without the catalogue: the compiled defaults plus what
	// the environment says. Whoever asks before the catalogue has been read —
	// the doctor at the shell, the startup check — gets this, and the pool
	// layers the published images on top at runtime.
	c.SandboxImages = sandbox.Resolve(c.SandboxImageEnv, nil)
	// The default image is the default profile's — one value, derived, so that
	// "the instance default" and "the base profile" cannot drift apart.
	c.SandboxImage = c.SandboxImages[sandbox.DefaultName()]
	// Secure cookie on by default as soon as the public URL is HTTPS.
	c.CookieSecure = getenvBool("COVEY_COOKIE_SECURE", strings.HasPrefix(c.PublicURL, "https://"))
	proxies, err := parseTrustedProxies(os.Getenv("COVEY_TRUSTED_PROXIES"))
	if err != nil {
		return c, err
	}
	c.TrustedProxies = proxies
	if c.IdentityProvider != "builtin" {
		return c, fmt.Errorf("identity provider %q: only 'builtin' is implemented in the MVP", c.IdentityProvider)
	}
	if c.SecretStore != "builtin" {
		return c, fmt.Errorf("secret store %q: only 'builtin' is implemented in the MVP", c.SecretStore)
	}
	return c, nil
}

// DataPlaneWarnings checks the address over which sandboxes connect back.
//
// The occasion was an outage: on a public instance COVEY_PUBLIC_URL had been
// set to the website's domain — an obvious move, the name suggests it. Every
// sandbox then dialled back over the open network, where the egress allowlist
// stopped it, and all agents failed with "daemon did not connect". That only
// became visible a minute later in the log of each individual session, not at
// startup.
//
// The check stays a warning and not an abort: there are setups in which the
// sandbox does reach the control plane under its public name. It is meant to
// voice the suspicion at startup, not to forbid an operation it cannot survey.
func (c Config) DataPlaneWarnings() []string {
	// Only the docker provider rewrites loopback to host.docker.internal and
	// therefore has a solid notion of "correct". For other providers any
	// address is conceivable.
	if c.SandboxProvider != "docker" {
		return nil
	}
	if isLoopbackPublic(c.PublicURL) {
		return nil
	}
	parsed, err := url.Parse(c.PublicURL)
	if err == nil && parsed.Hostname() == "host.docker.internal" {
		return nil
	}
	return []string{fmt.Sprintf(
		"COVEY_PUBLIC_URL points at %q — every sandbox has to reach the control plane "+
			"from THERE (COVEY_WS_URL), not the browser. If that address is not reachable "+
			"from inside the sandbox containers or not in the egress allowlist, all agents "+
			"fail with \"daemon did not connect\". "+
			"The website's address belongs in COVEY_SITE_URL.",
		c.PublicURL)}
}

// SecurityWarnings collects hardening hints for deployments that are not purely
// local. The messages are deliberately not fatal — local development and demos
// should run without ceremony — but they make insecure defaults visible at
// serve startup. Empty slice = nothing to complain about.
func (c Config) SecurityWarnings() []string {
	// Instances bound to localhost are development/demo — then stay silent.
	if isLoopbackPublic(c.PublicURL) {
		return nil
	}
	var w []string
	if !strings.HasPrefix(c.PublicURL, "https://") {
		w = append(w, "COVEY_PUBLIC_URL is not HTTPS — put it behind a TLS termination (reverse proxy) and set the public URL to https://")
	}
	if !c.CookieSecure {
		w = append(w, "session cookie without Secure flag — deliver it over HTTPS only (COVEY_COOKIE_SECURE=true as soon as TLS is terminated)")
	}
	if strings.Contains(c.DatabaseURL, "sslmode=disable") {
		w = append(w, "COVEY_DATABASE_URL uses sslmode=disable — in production enforce TLS to the database (sslmode=require or stricter)")
	}
	return w
}

// EgressEnforced says whether the allowlist is applied to the sandboxes this
// control plane starts: asked for (the default) and on a provider that can
// hold it. Only the docker provider puts a proxy between sandbox and network;
// everywhere else the list is kept and not applied.
func (c Config) EgressEnforced() bool {
	return c.EgressEnforce && c.SandboxProvider == "docker"
}

// RunningInContainer says whether this process runs inside a docker
// container, by the marker file docker puts at the root of every one. It is
// what decides whether a cooperative proxy on a free port can be reached at
// all: from a sibling sandbox only through a port the host publishes.
func RunningInContainer() bool {
	_, err := os.Stat("/.dockerenv")
	return err == nil
}

// CooperativeProxyUnreachable is the one configuration in which enforcement is
// on and nothing gets out: the cooperative proxy binds a free port inside a
// container, the sandboxes dial that port on the host, and no host publishes
// it. Every request of every agent is then refused — including the one to its
// own LLM.
func (c Config) CooperativeProxyUnreachable(inContainer bool) bool {
	return inContainer && c.EgressEnforced() && c.EgressIsolation != "network" && c.EgressListenAddr == ""
}

// EgressWarnings names the cases in which sandboxes reach any host. Unlike
// SecurityWarnings it speaks on localhost too: since enforcement is the
// default (#445), an open egress is either a decision somebody wrote down or
// a provider that cannot enforce — and neither should run silently.
func (c Config) EgressWarnings() []string {
	switch {
	case !c.EgressEnforce:
		return []string{"egress NOT enforced (COVEY_EGRESS_ENFORCE=false) — sandboxes reach any host; " +
			"the allowlists are kept but not applied. Remove the variable (or set it to true) to enforce them"}
	case c.SandboxProvider != "docker":
		return []string{fmt.Sprintf("egress NOT enforced — the sandbox provider %q cannot enforce the allowlist, "+
			"sandboxes reach any host; only the docker provider puts the egress proxy in between", c.SandboxProvider)}
	}
	return nil
}

func isLoopbackPublic(u string) bool {
	// Check the HOSTNAME, not the string: a `strings.Contains` would also take
	// https://localhost.example.com for development — and would then stay
	// silent about every insecurity on precisely a real, publicly reachable
	// instance.
	parsed, err := url.Parse(u)
	if err != nil {
		return false // unparseable = warn when in doubt
	}
	host := parsed.Hostname()
	if host == "" {
		// Without a scheme Go parses the value as a path; the host is then up front.
		host, _, _ = strings.Cut(strings.TrimPrefix(u, "//"), "/")
		host, _, _ = strings.Cut(host, ":")
	}
	switch strings.ToLower(host) {
	case "localhost", "127.0.0.1", "::1", "[::1]":
		return true
	}
	return false
}

// webhookSecretsFromEnv collects COVEY_<SYSTEM>_WEBHOOK_SECRET variables — a
// new target-system plugin needs no new config code.
func webhookSecretsFromEnv() map[string]string {
	out := map[string]string{}
	for _, kv := range os.Environ() {
		k, v, _ := strings.Cut(kv, "=")
		name, ok := strings.CutPrefix(k, "COVEY_")
		if !ok {
			continue
		}
		name, ok = strings.CutSuffix(name, "_WEBHOOK_SECRET")
		if !ok || name == "" || v == "" || name == "GITHUB_APP" {
			// COVEY_GITHUB_APP_WEBHOOK_SECRET belongs to the shared App, not to
			// a target system called github_app.
			continue
		}
		out[strings.ToLower(name)] = v
	}
	return out
}

func getenv(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func getenvBool(key string, fallback bool) bool {
	v := strings.TrimSpace(os.Getenv(key))
	if v == "" {
		return fallback
	}
	switch strings.ToLower(v) {
	case "1", "true", "yes", "on":
		return true
	case "0", "false", "no", "off":
		return false
	}
	return fallback
}

// splitList breaks a comma-separated ENV list into trimmed, non-empty values.
func splitList(raw string) []string {
	var out []string
	for _, part := range strings.Split(raw, ",") {
		if v := strings.TrimSpace(part); v != "" {
			out = append(out, v)
		}
	}
	return out
}

// privateRanges are what "private" stands for: loopback, the RFC-1918 ranges,
// the link-local ones and the IPv6 unique-local block. A reverse proxy sitting
// in front of covey lives in exactly one of them — in a docker network with an
// address nobody chose, which is why naming it by hand is no help.
var privateRanges = []string{
	"127.0.0.0/8", "::1/128",
	"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
	"169.254.0.0/16", "fe80::/10", "fc00::/7",
}

// parseTrustedProxies reads COVEY_TRUSTED_PROXIES. A single address counts as
// its own /32 resp. /128, so an operator can name the proxy without having to
// think about prefix lengths.
//
// A malformed entry is an error and not a skipped line: whoever names a proxy
// wants its header believed, and silently ignoring the entry would leave the
// installation with a limit that throttles everybody — visible only in
// production, and looking exactly like a limit set too low.
func parseTrustedProxies(raw string) ([]netip.Prefix, error) {
	var out []netip.Prefix
	for _, entry := range splitList(raw) {
		if strings.EqualFold(entry, "private") {
			for _, r := range privateRanges {
				out = append(out, netip.MustParsePrefix(r))
			}
			continue
		}
		if p, err := netip.ParsePrefix(entry); err == nil {
			out = append(out, p.Masked())
			continue
		}
		addr, err := netip.ParseAddr(entry)
		if err != nil {
			return nil, fmt.Errorf("COVEY_TRUSTED_PROXIES: %q is neither an address nor a CIDR nor \"private\"", entry)
		}
		out = append(out, netip.PrefixFrom(addr.Unmap(), addr.Unmap().BitLen()))
	}
	return out, nil
}

// getenvInt reads an integer from the environment. What is not readable as a
// number counts as unset: a half-read setting ("5g") would silently be a
// different one than the intended.
// offWhenZero maps a threshold of 0 or below to -1. The orchestrator reads 0 as
// "not set" and fills in its default, so a 0 passed through unchanged switched
// nothing off: COVEY_HOME_TIDY_ABOVE_GB=0 kept asking above 5 GB (#273).
func offWhenZero(n int64) int64 {
	if n <= 0 {
		return -1
	}
	return n
}

func getenvInt(key string, fallback int) int {
	v := strings.TrimSpace(os.Getenv(key))
	if v == "" {
		return fallback
	}
	n, err := strconv.Atoi(v)
	if err != nil {
		return fallback
	}
	return n
}

func getenvDuration(key string, fallback time.Duration) time.Duration {
	v := os.Getenv(key)
	if v == "" {
		return fallback
	}
	if d, err := time.ParseDuration(v); err == nil {
		return d
	}
	if secs, err := strconv.Atoi(v); err == nil {
		return time.Duration(secs) * time.Second
	}
	return fallback
}

// sandboxImageEnv reads the image of every profile in the catalogue from the
// environment. COVEY_SANDBOX_IMAGE stays valid for the default profile: it is
// the name from before the split, it is documented, and it is set in existing
// installations — an upgrade must not silently drop a configured image.
//
// Only the OVERRIDES, not the resolved map: since the workplace catalogue
// exists (spec/16), what a profile resolves to depends on a file that may
// change while the process runs, and something read once at startup cannot say
// it. What an operator has set is fixed at startup — that is this.
func sandboxImageEnv() map[string]string {
	overrides := map[string]string{}
	for _, p := range sandbox.All() {
		if v := strings.TrimSpace(os.Getenv(sandbox.EnvVar(p.Name))); v != "" {
			overrides[p.Name] = v
		}
	}
	if v := strings.TrimSpace(os.Getenv("COVEY_SANDBOX_IMAGE")); v != "" {
		if _, set := overrides[sandbox.DefaultName()]; !set {
			overrides[sandbox.DefaultName()] = v
		}
	}
	return overrides
}

// DefaultHomeExcludes is the junk class: paths that restore nothing but the
// tool that reads them anyway. Leaving them out costs nothing — neither a
// restore nor a decision.
//
// Deliberately NOT in it: the package caches (.npm, .gradle, .pub-cache,
// .composer). Leaving them out saves storage and scan time and costs a
// renewed download on the next host. For an agent that always lands on the
// same runner that is a bad trade; for one that wanders, a good one. That is
// a decision per installation, and for that there is the variable — a default
// that makes the decision would be a guess about someone else's operating
// conditions.
//
// The measured trigger: a home of 19.1 GB, inside it __pycache__, .dartServer
// and a hand-built apt tree, scanned on every wake and written back after
// every run (34 s to check, 140 s to store).
var DefaultHomeExcludes = []string{
	"__pycache__",
	".dartServer",
	".cache/pip",
	".cache/ms-playwright",
	"*.pyc",
	"*.tmp",
	"aptroot/debs",
	"aptroot/lists",
	// The data directory of the test database (see Dockerfile.sandbox.dev):
	// scratch work by definition. Backing it up too would mean trading one
	// kind of ballast for another.
	".local/share/mariadb",
}

// homeExcludes reads the setting: empty = the default, "none" = none
// at all (everything is stored), otherwise exactly what stands there.
//
// "none" is needed because an empty variable no longer means "exclude
// nothing" — whoever wants the old state has to be able to say it.
func homeExcludes(v string) []string {
	list := splitList(v)
	if len(list) == 0 {
		return DefaultHomeExcludes
	}
	if len(list) == 1 && strings.EqualFold(strings.TrimSpace(list[0]), "none") {
		return nil
	}
	return list
}

// unsignedWebhooksFromEnv reads COVEY_UNSIGNED_WEBHOOKS: the systems an
// operator explicitly lets in without a signature.
func unsignedWebhooksFromEnv() map[string]bool {
	out := map[string]bool{}
	for _, name := range strings.Split(os.Getenv("COVEY_UNSIGNED_WEBHOOKS"), ",") {
		if name = strings.ToLower(strings.TrimSpace(name)); name != "" {
			out[name] = true
		}
	}
	return out
}

// GitHubAppConfig is the platform's shared GitHub App.
type GitHubAppConfig struct {
	ID            int64
	Slug          string
	PrivateKey    string // PEM; COVEY_GITHUB_APP_PRIVATE_KEY or …_PRIVATE_KEY_FILE
	WebhookSecret string
	ClientID      string
	ClientSecret  string
}

// Enabled reports whether the shared App is configured completely.
func (g GitHubAppConfig) Enabled() bool {
	return g.ID != 0 && g.Slug != "" && g.PrivateKey != "" && g.ClientID != "" && g.ClientSecret != ""
}

func gitHubAppFromEnv() GitHubAppConfig {
	id, _ := strconv.ParseInt(strings.TrimSpace(os.Getenv("COVEY_GITHUB_APP_ID")), 10, 64)
	key := os.Getenv("COVEY_GITHUB_APP_PRIVATE_KEY")
	if f := strings.TrimSpace(os.Getenv("COVEY_GITHUB_APP_PRIVATE_KEY_FILE")); key == "" && f != "" {
		if b, err := os.ReadFile(f); err == nil {
			key = string(b)
		}
	}
	return GitHubAppConfig{
		ID:            id,
		Slug:          strings.TrimSpace(os.Getenv("COVEY_GITHUB_APP_SLUG")),
		PrivateKey:    key,
		WebhookSecret: os.Getenv("COVEY_GITHUB_APP_WEBHOOK_SECRET"),
		ClientID:      strings.TrimSpace(os.Getenv("COVEY_GITHUB_APP_CLIENT_ID")),
		ClientSecret:  os.Getenv("COVEY_GITHUB_APP_CLIENT_SECRET"),
	}
}
