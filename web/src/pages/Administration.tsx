import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { NavLink, Navigate, Route, Routes } from "react-router";
import { api, type Agent, type Human, type OrgCostReport, type Organization, type Principal } from "../api";
import Diagnostics from "./Diagnostics";
import { VoiceProviderSettings } from "../components/VoiceProviderSettings";
import { AccessProvisioningSettings, ChatToneSettings, CompanyDescription, PlatformRepo, PushSettings, ReachSettings, RecordingSettings, TriageSettings } from "./Org";
import { ProfileFieldsSettings } from "./Organizations";
import { OrgVoiceDefaults } from "./voices/Slots";
import { OrgAccessSettings } from "../components/AgentAccess";
import { OrgMessengerSettings } from "../components/OrgMessengers";
import OrgRepository from "./OrgRepository";
import { ConfigSourceSettings } from "../components/ConfigSource";
import MailServer from "./MailServer";
import Users from "./Users";
import SSOSettings from "../components/SSOSettings";
import { fmtUSD } from "../format";
import { atLevel, useLevel } from "../level";

// The administration panel: THIS organisation, not the installation.
//
// The dividing line to the platform panel is a question, not a role list: does
// this apply only to the tenant I am working in right now? Then it stands here —
// and the role that opens it is granted by the organisation itself (org_admin).
//
// Deliberately lean. Secrets, target systems, skills, templates, runtimes,
// guard rails and egress stay in the main navigation: that is daily work on
// the workforce, not administration of the organisation.
export default function Administration({ me }: { me: Principal }) {
  return (
    <Routes>
      <Route index element={<Profile me={me} />} />
      <Route path="members" element={<Members me={me} />} />
      <Route path="sign-in" element={<SignIn me={me} />} />
      <Route path="usage" element={<Usage />} />
      {/* The audit trail had a tab here as well as its own entry in the
          navigation — one page, two places (#743). The address stays valid. */}
      <Route path="audit" element={<Navigate to="/audit" replace />} />
      <Route path="diagnostics" element={<DiagnosticsTab me={me} />} />
    </Routes>
  );
}

/* Members, the sign-in and the diagnostics are places of their own in the
   navigation (#926); only what this page holds itself are its tabs. */
function Header({ title = "place.settings", tabs = false }: { title?: string; tabs?: boolean }) {
  const { t } = useTranslation();
  const own = useQuery({ queryKey: ["own-org"], queryFn: () => api<Organization>("/org") });
  return (
    <>
      <div className="flex items-baseline gap-3 mb-1">
        <h1 className="page-title">{t(title)}</h1>
        <span className="muted">{own.data?.name ?? t("administration.subtitle")}</span>
      </div>
      {tabs && (
        <nav className="subnav">
          <NavLink to="/administration" end className={({ isActive }) => (isActive ? "active" : "")}>
            {t("administration.tabProfile")}
          </NavLink>
          <NavLink to="/administration/usage" className={({ isActive }) => (isActive ? "active" : "")}>
            {t("administration.tabUsage")}
          </NavLink>
        </nav>
      )}
    </>
  );
}

/* The organisation's master data.
 *
 * The same cards also stand on the org chart, and that is deliberate: the
 * description text belongs where you have it in sight while reading the org
 * chart. They stand here because someone who administers the organisation
 * looks for them there. One store, two ways in — the same component, no second
 * editor (same pattern as ACCESS.md as a text view onto the UI store). */
function Profile({ me }: { me: Principal }) {
  const { t } = useTranslation();
  /* Twelve cards in one column read as a heap (#743). Grouped by what they
     are about; the two that only an operator needs — how deep runs are
     recorded, which repository the platform reads — stand on the technical
     level (#926). */
  const level = useLevel();
  return (
    <div>
      <Header tabs />
      <p className="muted text-xs mb-4" style={{ maxWidth: 640 }}>
        {t("administration.profileDesc")}
      </p>
      <ConfigSourceSettings />
      {me?.Role === "org_admin" && <OrgRepository always={atLevel(level, "tech")} />}
      <h2 className="settings-group">{t("administration.groupCompany")}</h2>
      <div className="settings-grid">
        <CompanyDescription />
        <div>
          <ProfileFieldsSettings />
        </div>
      </div>
      <h2 className="settings-group">{t("administration.groupWork")}</h2>
      <div className="settings-grid">
      <TriageSettings />
      <ReachSettings me={me} />
      <PushSettings />
      <AccessProvisioningSettings />
      {me?.Role === "org_admin" && <MailServer />}
      <OrgAccessSettings isAdmin={me?.Role === "org_admin"} />
      <OrgMessengerSettings canEdit={me?.Role === "org_admin" || me?.Role === "security"} />
      </div>
      <h2 className="settings-group">{t("administration.groupVoice")}</h2>
      <div className="settings-grid">
      <ChatToneSettings me={me} />
      <VoiceProviderSettings me={me} />
      <OrgVoiceDefaults me={me} />
      </div>
      {atLevel(level, "tech") && (
        <>
          <h2 className="settings-group">{t("administration.advanced")}</h2>
          <div className="settings-grid">
            <RecordingSettings />
            <PlatformRepo />
          </div>
        </>
      )}
    </div>
  );
}

function Members({ me }: { me: Principal }) {
  return (
    <div>
      <Header title="nav.members" />
      <Users me={me} embedded />
    </div>
  );
}

/* The diagnostics ask what a restart would change here and which agent configs
   have to catch up after an upgrade. org_admin answers both — the same role
   that opens this panel, which is why it stands here too. It additionally
   stays in the main navigation: whoever checks after an upgrade looks for
   it where they walk day to day (same pattern as with the audit). */
function DiagnosticsTab({ me }: { me: Principal }) {
  return (
    <div>
      <Header title="place.diagnostics" />
      <Diagnostics me={me} embedded />
    </div>
  );
}

/* Single sign-on has a tab of its own (#743). It used to open the members
   tab — issuer URL, domains, TXT records — and pushed the list of people
   below the fold, although it is set up once and the list is what one
   comes for. */
function SignIn({ me }: { me: Principal }) {
  return (
    <div>
      <Header title="place.signIn" />
      <SSOSettings me={me} />
    </div>
  );
}

/* What this organisation consumes.
 *
 * The quotas from FR-002 P6 do not exist yet — what does exist are the
 * numbers they will one day be checked against. Showing them here is no
 * placeholder: "how many agents are running, what did they cost" is the
 * question an org admin has at month's end, and it stood spread over three
 * pages so far. */
function Usage() {
  const { t } = useTranslation();
  const agents = useQuery({ queryKey: ["agents"], queryFn: () => api<Agent[]>("/agents") });
  const users = useQuery({ queryKey: ["users"], queryFn: () => api<Human[]>("/users"), retry: false });
  const cost = useQuery({
    queryKey: ["cost", "org", "30d"],
    queryFn: () => api<OrgCostReport>("/cost/org?days=30"),
  });

  // "Not sleeping" is the most honest definition of busy the status column
  // yields: triggered, triage, working. killed does not count — a stopped
  // agent consumes nothing.
  const beschaeftigt = (agents.data ?? []).filter(
    (a) => a.status !== "sleeping" && a.status !== "killed",
  ).length;

  return (
    <div>
      <Header tabs />
      <p className="muted text-xs mb-4" style={{ maxWidth: 640 }}>
        {t("administration.usageDesc")}
      </p>
      <div className="stat-grid mb-6">
        <div className="card stat">
          <div className="v">{users.data?.length ?? "–"}</div>
          <div className="l">{t("administration.members")}</div>
        </div>
        <div className="card stat">
          <div className="v">{agents.data?.length ?? "–"}</div>
          <div className="l">{t("administration.agents")}</div>
        </div>
        <div className="card stat">
          <div className="v">{agents.data ? beschaeftigt : "–"}</div>
          <div className="l">{t("administration.agentsActive")}</div>
        </div>
        <div className="card stat">
          <div className="v">
            {cost.data ? fmtUSD(cost.data.total_usd) : "–"}
          </div>
          <div className="l">{t("administration.cost30d")}</div>
        </div>
      </div>
    </div>
  );
}
