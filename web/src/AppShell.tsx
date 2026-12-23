/* The signed-in interface: the side menu, the frame and the pages
   behind it.

   It stands in its own file because it is meant to be its own bundle.
   Before, everything hung on App.tsx, and App.tsx hangs on the public
   website — whoever called the start page loaded overview, backlog, guardrails,
   secrets, org chart and audit trail along with it: 1,17 MB, of which close to
   half goes unused on this page. A visitor should pay for the marketing
   page, not the application (#122).

   The pages behind the sign-in are loaded once more, each on its own.
   Whoever opens the overview does not need the platform administration — and
   whoever never opens it, never. */

import { maySetUp } from "./onboarding/maySetUp";
import { Suspense, lazy, useEffect, useRef, useState, useCallback } from "react";
import { useQuery } from "@tanstack/react-query";
import { NavLink, Navigate, Route, Routes, useLocation, useParams } from "react-router";
import { useTranslation } from "react-i18next";
import {
  api,
  buildInfo,
  inbox,
  istSystemAdmin,
  type Agent,
  type Department,
  type Principal,
} from "./api";
import i18n, { initialLang, ladeSprache } from "./i18n";
import HelpDrawer from "./components/HelpDrawer";
import { NavIcon } from "./components/navicons";
import { ConfigSourceNotice, useConfigClosed } from "./components/ConfigSource";
import Rail, { PHONE } from "./components/Rail";
import { useDrawer, useNarrow } from "./components/ConsoleDrawer";
import Suche, { useSucheKuerzel } from "./components/Suche";

/* The look of the interface comes with it, not before it — see app.css. */
import "./app.css";

const Dashboard = lazy(() => import("./pages/Dashboard"));
const AgentPage = lazy(() => import("./pages/Agent"));
const Inbox = lazy(() => import("./pages/Inbox"));
const Workflows = lazy(() => import("./pages/workflows/Workflows"));
const WorkflowPage = lazy(() => import("./pages/workflows/WorkflowPage"));
const Notes = lazy(() => import("./pages/Notes"));
const Guardrails = lazy(() => import("./pages/Guardrails"));
const Secrets = lazy(() => import("./pages/Secrets"));
const Skills = lazy(() => import("./pages/Skills"));
const Voices = lazy(() => import("./pages/Voices"));
const VoicePage = lazy(() => import("./pages/VoicePage"));
const Administration = lazy(() => import("./pages/Administration"));
const Platform = lazy(() => import("./pages/Platform"));
const Org = lazy(() => import("./pages/Org"));
const PersonPage = lazy(() => import("./pages/Person"));
const Targets = lazy(() => import("./pages/Targets"));
const Egress = lazy(() => import("./pages/Egress"));
const Requests = lazy(() => import("./pages/Requests"));
const Infrastructure = lazy(() => import("./pages/Infrastructure"));
const Audit = lazy(() => import("./pages/Audit"));
const Templates = lazy(() => import("./pages/Templates"));
const NewAgent = lazy(() => import("./pages/NewAgent"));
const Setup = lazy(() => import("./pages/Setup"));
const Costs = lazy(() => import("./pages/Costs"));


function NavItem({
  to,
  icon,
  label,
  end,
  count,
  except,
  also,
}: {
  to: string;
  icon: string;
  label: string;
  end?: boolean;
  count?: number;
  /** A sub-path with an entry of its own: there this one stays unmarked. */
  except?: string;
  /** Marked as well, where the address alone does not say so. */
  also?: boolean;
}) {
  const { pathname } = useLocation();
  const elsewhere = except != null && (pathname === except || pathname.startsWith(except + "/"));
  return (
    <NavLink to={to} end={end} className={({ isActive }) => `nav-item ${(isActive && !elsewhere) || also ? "active" : ""}`}>
      <NavIcon name={icon} />
      {label}
      {count != null && count > 0 && <span className="count">{count}</span>}
    </NavLink>
  );
}


// Foot of the main column: which build runs here. After a deploy the first
// question — version, commit and build time come from the binary itself
// (internal/buildinfo). Deliberately not in the sidebar: that stays
// reserved for the navigation. The full details stand in the tooltip.
function BuildLine() {
  const { t, i18n } = useTranslation();
  const q = useQuery({
    queryKey: ["version"],
    queryFn: buildInfo,
    staleTime: Infinity, // changes only with a restart of the server
    retry: false,
  });
  const b = q.data;
  if (!b) return null;

  const built = b.built_at ? new Date(b.built_at) : null;
  const valid = built && !isNaN(built.getTime());
  const fmt: Intl.DateTimeFormatOptions = { day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit" };
  const version = b.version + (b.dirty ? "-dirty" : "");
  const short = [version, b.commit.slice(0, 7)].filter(Boolean).join(" · ");
  const title = [
    short,
    valid ? t("version.builtAt", { when: built.toLocaleString(i18n.language, fmt) }) : null,
    b.go,
  ]
    .filter(Boolean)
    .join("\n");

  return (
    <div className="main-build" title={title}>
      {short}
      {valid && <span className="bt"> · {built.toLocaleString(i18n.language, fmt)}</span>}
      {/* covey runs as a network service under AGPL-3.0. The source link
          stands here because that is exactly the duty an operator otherwise
          overlooks — and because it should be reachable from every page. */}
      {b.source && (
        <div className="bt">
          <a className="build-src" href={b.source} target="_blank" rel="noopener noreferrer">
            {t("version.source")}
          </a>
        </div>
      )}
    </div>
  );
}

/* The page's name in the bar above it at phone width (#463), where the
   navigation that otherwise says where one is sits behind a button. The
   longest matching entry wins, so /agents/42 is still "Agents". */
const PAGE_TITLES: [string, string][] = [
  ["/agents", "nav.agents"],
  ["/workflows", "nav.workflows"],
  ["/inbox", "nav.inbox"],
  ["/costs", "nav.costs"],
  ["/org", "nav.org"],
  ["/secrets", "nav.secrets"],
  ["/targets", "nav.targets"],
  ["/skills", "nav.skills"],
  ["/voices", "nav.voices"],
  ["/templates", "nav.templates"],
  ["/infrastructure", "nav.infrastructure"],
  ["/guardrails", "nav.guardrails"],
  ["/egress", "nav.egress"],
  ["/audit", "nav.audit"],
  ["/requests", "nav.requests"],
  ["/administration", "nav.administration"],
  ["/administration/members", "nav.members"],
  ["/platform", "nav.platform"],
  ["/people", "nav.profile"],
  ["/notes", "mobile.notizen"],
];

function pageTitleKey(path: string): string {
  const hit = PAGE_TITLES.filter(([p]) => path === p || path.startsWith(p + "/")).sort((a, b) => b[0].length - a[0].length)[0];
  return hit ? hit[1] : "team.verwaltung";
}

export default function AppShell({ me, onLogout }: { me: Principal; onLogout: () => void }) {
  const { t } = useTranslation();
  const location = useLocation();
  const closed = useConfigClosed();
  const [helpOpen, setHelpOpen] = useState(false);
  /* Sitz, Organisationswechsel, Erscheinungsbild, Sprache und Abmelden liegen
     im Fuß (components/ShellFoot.tsx) — er ist in beiden Schalen derselbe. */

  /* The language choice of the interface is a personal setting and stands
     in localStorage. The sign-in area follows the address, the
     signed-in interface follows the choice — here it is caught up as soon as
     the interface takes over.

     It is the same decision as at startup (initialLang in i18n.ts), and
     that is why it stands in one place: saved choice, otherwise the language
     of the browser, otherwise the base language. If a fixed "en" stood here, the
     interface would tip anyone who comes in without a saved choice, right after
     the sign-in, from the language of their browser to English — the
     sign-in page had already greeted them in their own.

     The path is "/" here and not the real one: an app address carries no
     language, and that of the sign-in area is over with the sign-in. */
  useEffect(() => {
    const gewaehlt = initialLang("/");
    if (i18n.language !== gewaehlt) void ladeSprache(gewaehlt);
  }, []);

  /* At phone width the navigation is a drawer (#463). It closes on every
     navigation, and when the window grows past the break — there it is a
     column again and "open" means nothing. */
  const narrow = useNarrow();
  const phone = useNarrow(PHONE);
  /* On a phone search and the person sit in the bar above the page. */
  const [toolsSlot, setToolsSlot] = useState<HTMLDivElement | null>(null);
  const [menuOpen, setMenuOpen] = useState(false);
  const drawerOpen = narrow && menuOpen;
  const menuPanel = useRef<HTMLElement>(null);
  const menuButton = useRef<HTMLButtonElement>(null);
  const closeMenu = useCallback(() => setMenuOpen(false), []);
  useEffect(() => setMenuOpen(false), [location.pathname, narrow]);
  useDrawer(drawerOpen, closeMenu, menuPanel, menuButton);

  // "?" opens the help from anywhere — except while typing in form fields.
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement;
      if (t.tagName === "INPUT" || t.tagName === "TEXTAREA" || t.tagName === "SELECT" || t.isContentEditable) return;
      if (e.key === "?") {
        e.preventDefault();
        setHelpOpen((v) => !v);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  /* One counter for both. Approvals and open points are different
     things (there an agent waits, here nobody does) — but they need
     the same person, and two numbers side by side are one more question that
     someone would have to answer while walking past. The separation stands on the
     page, where it belongs. */
  /* Einhundert statt einer: Die Zahl an der Navigation kommt aus `pending`
     und hinge auch an einer einzigen Zeile, aber die Suche will wissen, WER
     wartet — und dafür braucht sie die Liste. Eine Abfrage für beides. */
  const inboxCount = useQuery({
    queryKey: ["inbox", "count"],
    queryFn: () => inbox({ status: "open", limit: 100 }),
    refetchInterval: 15000,
  });
  const pending = inboxCount.data?.pending ?? 0;

  /* Dieselbe Suche wie im Team, nur führt sie hier auf die Agentenseite.
     Die beiden Abfragen teilen sich den Cache mit den Seiten, die sie
     ohnehin brauchen — die Schale fragt den Server deshalb nicht öfter. */
  const [sucheOffen, setSucheOffen] = useState(false);
  /* Der markierte Kollege. Er liegt in der Schale und nicht in der
     Überblendung, weil die Überblendung nicht gerendert wird, solange sie zu
     ist — und der Verlauf sie genau so aufmacht: markiert. */
  const [sucheFokus, setSucheFokus] = useState<Agent | null>(null);
  const sucheOeffnen = useCallback((a?: Agent) => {
    setSucheFokus(a ?? null);
    setSucheOffen(true);
  }, []);
  useSucheKuerzel(() => sucheOeffnen());
  const agenten = useQuery({
    queryKey: ["agents"],
    queryFn: () => api<Agent[] | null>("/agents"),
    staleTime: 60_000,
  });
  const abteilungen = useQuery({
    queryKey: ["departments"],
    queryFn: () => api<Department[] | null>("/departments"),
    staleTime: 300_000,
  });
  const wartetBei = new Set((inboxCount.data?.items ?? []).map((e) => e.agent_id));

  /* The onboarding runs without the shell: no side menu, no help shelf,
     nothing that calls from the side. Its questions are the one thing
     somebody should do the first time, and a navigation offering thirteen
     other places invites clicking them away. The way out stands visibly at
     the top: it can be skipped, but not in passing. */
  if (location.pathname === "/setup") {
    return (
      <Suspense fallback={null}>
        <Setup me={me} />
      </Suspense>
    );
  }

  /* A new colleague is met the same way (#889). */
  if (location.pathname === "/agents/new" && maySetUp(me) && !closed) {
    return (
      <Suspense fallback={null}>
        <NewAgent me={me} />
      </Suspense>
    );
  }

  /* Workflows are a place of their own in the rail (#560); their pages
     need the width, and the console's navigation has nothing to say there. */
  const inWorkflows = location.pathname === "/workflows" || location.pathname.startsWith("/workflows/");
  /* With the team surface the agent list and the org chart are two views of
     the team (components/TeamAnsichten.tsx): the sidebar marks Team there and
     keeps the console's navigation out of the way. */
  const teamAnsicht = !!me.TeamSurface && (location.pathname === "/agents" || location.pathname === "/org");

  return (
    <div className="flex min-h-screen tm-drei">
      {/* The same rail as in the team (#389): it stays when one moves to
          the settings; this column beside it is the console's navigation. */}
      {drawerOpen && <div className="konsole-scrim" onClick={closeMenu} aria-hidden="true" />}
      {/* One sidebar (#864): the areas above, this area's own navigation
          below. On a narrow window the wrapper dissolves and the two are
          the rail and the drawer they were. */}
      <div className="seite">
        <Rail
          me={me}
          active={location.pathname === "/notes" ? "notes" : inWorkflows ? "workflows" : teamAnsicht ? "live" : "admin"}
          onLogout={onLogout}
          onHelp={() => setHelpOpen(true)}
          onSearch={() => sucheOeffnen()}
          toolsSlot={toolsSlot}
        >
        {!inWorkflows && (
          <aside
            ref={menuPanel}
            id="konsole-nav"
            className={`sidebar konsole-spalte${drawerOpen ? " offen" : ""}${teamAnsicht ? " team-ansicht" : ""}`}
            aria-label={t("team.verwaltung")}
            /* A link to the page one is on changes no address; it closes too. */
            onClick={(e) => drawerOpen && (e.target as Element).closest("a") && closeMenu()}
            {...(narrow ? { role: "dialog", "aria-modal": drawerOpen || undefined, inert: !drawerOpen || undefined } : {})}
          >
            <div className="tm-spalte-kopf">
              <h1 className="tm-spalte-titel">{t("team.verwaltung")}</h1>
            </div>
            {/* Four groups, in the order they are needed (#743): the daily
                work on top; the workforce's tools; what keeps it safe; the
                organisation itself. The last group used to sit behind a toggle
                that was closed by default — the member list three clicks deep. */}
            <div className="nav-group">
              {!me.TeamSurface && <NavItem to="/agents" end icon="robot" label={t("nav.agents")} />}
              {/* With the team surface, decisions are made in the conversation
                  with the agent (#391); the inbox is for installations without it. */}
              {!me.TeamSurface && <NavItem to="/inbox" icon="bell" label={t("nav.inbox")} count={pending} />}
              {!me.TeamSurface && <NavItem to="/org" icon="sitemap" label={t("nav.org")} />}
              <NavItem to="/costs" icon="chart" label={t("nav.costs")} />
            </div>
            <div className="nav-sec">{t("nav.setup")}</div>
            <div className="nav-group">
              <NavItem to="/targets" icon="plug" label={t("nav.targets")} />
              <NavItem to="/secrets" icon="key" label={t("nav.secrets")} />
              <NavItem to="/skills" icon="book" label={t("nav.skills")} />
              <NavItem to="/voices" icon="chat" label={t("nav.voices")} />
              <NavItem to="/templates" icon="copy" label={t("nav.templates")} />
            </div>
            <div className="nav-sec">{t("nav.control")}</div>
            <div className="nav-group">
              <NavItem to="/guardrails" icon="shield" label={t("nav.guardrails")} />
              <NavItem to="/egress" icon="globe" label={t("nav.egress")} />
              {/* The audit trail is for those who review it: org admin,
                  security, auditor. Agent owners and controlling stand
                  in it themselves. */}
              {["org_admin", "security", "auditor"].includes(me.Role) && (
                <NavItem to="/audit" icon="clipboard" label={t("nav.audit")} />
              )}
              {/* Only those who may fetch the request log should read it (the API
                  lets `org_admin` and `security` through) — otherwise the menu
                  showed a path that ends in a 403. */}
              {(me.Role === "org_admin" || me.Role === "security") && (
                <NavItem to="/requests" icon="exchange" label={t("nav.requests")} />
              )}
            </div>
            {/* Two scopes, two levels that open them. Members and settings
                manage THIS organisation, so they belong to the role the
                organisation grants itself. The platform manages the
                installation and hangs on the account, where no organisation can
                hand it out (FR-003, finding F). Infrastructure — runtimes,
                workplaces, runners — is the most technical page, so it moved
                down here, open to everyone as before. */}
            <div className="nav-sec">{t("nav.administrationSection")}</div>
            <div className="nav-group">
              {me.Role === "org_admin" && (
                <>
                  <NavItem
                    to="/administration/members"
                    icon="user"
                    label={t("nav.members")}
                    also={location.pathname.startsWith("/people/") && (location.state as { from?: string } | null)?.from === "members"}
                  />
                  <NavItem to="/administration" except="/administration/members" icon="cog" label={t("nav.administration")} />
                </>
              )}
              <NavItem to="/infrastructure" icon="server" label={t("nav.infrastructure")} />
              {istSystemAdmin(me) && <NavItem to="/platform" icon="box" label={t("nav.platform")} />}
            </div>
          </aside>
        )}
        </Rail>
      </div>
      <main className="flex-1 min-w-0 flex flex-col konsole-haupt">
        {/* Workflows have no drawer, but on a phone they need the bar for
            search and the person like every page. */}
        {narrow && (!inWorkflows || phone) && (
          <div className="konsole-bar">
            {!inWorkflows && (
              <button
                ref={menuButton}
                className="icon-btn konsole-bar-knopf"
                onClick={() => setMenuOpen((v) => !v)}
                aria-label={t("nav.menu")}
                aria-expanded={drawerOpen}
                aria-controls="konsole-nav"
              >
                <NavIcon name="menu" />
              </button>
            )}
            <span className="konsole-bar-titel">{t(pageTitleKey(location.pathname))}</span>
            {phone && <div className="kopf-werkzeug" ref={setToolsSlot} />}
          </div>
        )}
        {/* Full width. A hard cap of 1080px came from the time when this was
            mostly forms; by now it is boards, tables and the three-column wiki
            area that lack the room — on a wide screen a third stayed empty on
            the right. Reading width is therefore the business of the content
            that needs it (see `.measure` in styles.css), not of the
            frame. */}
        <div key={location.pathname} className="fade flex-1 konsole-inhalt">
          {/* Every page is its own bundle and arrives only when it is
              called for. No placeholder: the frame already stands, and a
              spinner for two hundred milliseconds is a flicker, not a
              signal. */}
          <ConfigSourceNotice />
          <Suspense fallback={null}>
          <Routes>
            <Route path="/agents" element={<Dashboard me={me} />} />
            <Route path="/agents/:id" element={<AgentPage me={me} />} />
            <Route path="/workflows" element={<Workflows me={me} />} />
            <Route path="/workflows/:id" element={<WorkflowPage me={me} />} />
            <Route path="/templates" element={<Templates me={me} />} />
            <Route path="/skills" element={<Skills me={me} />} />
            <Route path="/voices" element={<Voices me={me} />} />
            <Route path="/voices/:id" element={<VoicePage me={me} />} />
            <Route path="/org" element={<Org me={me} />} />
            <Route path="/costs" element={<Costs />} />
            <Route path="/people/:id" element={<PersonPage me={me} />} />
            <Route path="/profile" element={<Navigate to={`/people/${me.ID}`} replace />} />
            <Route path="/inbox" element={me.TeamSurface ? <Navigate to="/team" replace /> : <Inbox me={me} />} />
            {/* With the team surface the notes live beside the colleagues
                (#388); the old address leads there. */}
            <Route path="/notes" element={me.TeamSurface ? <Navigate to="/team/notes" replace /> : <Notes />} />
            {/* The old addresses stay valid: both were linked to. */}
            <Route path="/approvals" element={<Navigate to="/inbox" replace />} />
            <Route path="/improvements" element={<Navigate to="/inbox" replace />} />
            <Route path="/guardrails" element={<Guardrails me={me} />} />
            <Route path="/secrets" element={<Secrets me={me} />} />
            {/* The two administration areas. They differ not in the duties
                but in the reach: `/administration` manages the organisation
                this session is currently working in,
                `/platform` the installation with all its tenants. */}
            <Route
              path="/administration/*"
              element={me.Role === "org_admin" ? <Administration me={me} /> : <Navigate to="/agents" replace />}
            />
            <Route
              path="/platform/*"
              element={istSystemAdmin(me) ? <Platform me={me} /> : <Navigate to="/agents" replace />}
            />
            {/* The old addresses stay valid — both were linked to and
                bookmarked. */}
            <Route path="/users" element={<Navigate to="/administration/members" replace />} />
            <Route path="/orgs" element={<Navigate to="/platform" replace />} />
            <Route path="/infrastructure/*" element={<Infrastructure me={me} />} />
            {/* The old addresses stay valid: all three were linked to and
                bookmarked, and a bookmark that leads nowhere is the worst way
                to notice a restructure. */}
            <Route path="/runtimes" element={<Navigate to="/infrastructure" replace />} />
            <Route path="/workplaces" element={<Navigate to="/infrastructure/workplaces" replace />} />
            <Route path="/requests" element={<Requests me={me} />} />
            <Route path="/runners" element={<Navigate to="/infrastructure/runners" replace />} />
            {/* Diagnostics sits in administration (the "Diagnostics" tab). The
                old address stays valid: it is linked in runbooks, and
                a dead bookmark is the worst way to notice a
                restructure. */}
            <Route path="/diagnostics" element={<Navigate to="/administration/diagnostics" replace />} />
            <Route path="/audit" element={<Audit />} />
            <Route path="/targets" element={<Targets me={me} />} />
            <Route path="/egress/*" element={<Egress me={me} />} />
            {/* Reached only while the team surface is off (#328): a thread
                link — a bookmark, a search hit — leads to the agent it is
                about instead of to the list. */}
            <Route path="/team/:id" element={<TeamZuAgent />} />
            <Route path="*" element={<Navigate to="/agents" />} />
          </Routes>
          </Suspense>
        </div>
        <BuildLine />
      </main>
      <Suche
        offen={sucheOffen}
        onClose={() => setSucheOffen(false)}
        agents={agenten.data ?? []}
        departments={abteilungen.data ?? []}
        wartetBei={wartetBei}
        pfad={(a) => `/agents/${a.id}`}
        fokus={sucheFokus}
        onFokus={setSucheFokus}
      />
      <HelpDrawer open={helpOpen} onClose={() => setHelpOpen(false)} />
    </div>
  );
}

function TeamZuAgent() {
  const { id = "" } = useParams();
  return <Navigate to={`/agents/${id}`} replace />;
}
