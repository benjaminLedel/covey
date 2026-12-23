import { useState, useEffect } from "react";
import { useQuery } from "@tanstack/react-query";
import { Link, Navigate, useParams, useSearchParams } from "react-router";
import { useTranslation } from "react-i18next";
import { api, isDraft, isNotFound, type Agent, type Principal, type Verlauf } from "../api";
import { AgentFiles } from "../components/AgentFiles";
import { AgentHome } from "../components/AgentHome";
import { useConfigClosed } from "../components/ConfigSource";
import { MetaOnlyNotice } from "../components/AgentAccess";
import { atLeast, canFiles, canManage, canRecord, canSecrets, canSetUpTargets, canWork } from "./agent/roles";
import { AgentActions, AgentState, DraftBanner } from "./agent/Head";
import { AgentTooling } from "./agent/Tooling";
import { AgentSettings } from "./agent/Settings";
import { CostBar } from "./agent/CostBar";
import { Performance } from "./agent/Performance";
import { LintFindings } from "./agent/LintFindings";
import { WorkRecord } from "./agent/WorkRecord";
import { Backlog } from "./agent/Backlog";
import { Recording } from "./agent/Recording";
import { Memories } from "./agent/Memories";

// The valid values of ?tab=. The second group is merged, but as a URL still
// valid: shared links and bookmarks should not run into empty space, but
// land where the content now lives (see MOVED below).
// Plus the English names of the German slugs — whoever types "workspace" or
// "settings" means the workspace or the settings.
const TABS = [
  "backlog", "recording", "akte", "memory", "dateien", "werkzeuge", "einstellungen",
  "heartbeat", "tools", "skills", "webhook", "config", "secrets", "egress", "dreams",
  "workspace", "files", "settings",
] as const;
type TabKey = (typeof TABS)[number];

// MOVED: old tab → [new tab, parameter name, value].
const MOVED: Partial<Record<TabKey, [TabKey, string, string]>> = {
  heartbeat: ["einstellungen", "sub", "heartbeat"],
  webhook: ["einstellungen", "sub", "webhook"],
  config: ["einstellungen", "sub", "config"],
  secrets: ["einstellungen", "sub", "secrets"],
  egress: ["einstellungen", "sub", "egress"],
  settings: ["einstellungen", "sub", "general"],
  tools: ["werkzeuge", "sub", "mcp"],
  skills: ["werkzeuge", "sub", "skills"],
  dreams: ["memory", "view", "dreams"],
  workspace: ["dateien", "dir", ""],
  files: ["dateien", "dir", ""],
};

export default function AgentPage({ me }: { me: Principal }) {
  const { t } = useTranslation();
  const { id } = useParams<{ id: string }>();
  const agent = useQuery({
    queryKey: ["agent", id],
    queryFn: () => api<Agent>(`/agents/${id}`),
    // A 404 does not change on a second try; everything else keeps the default one retry.
    retry: (failures, err) => !isNotFound(err) && failures < 1,
  });
  // Tab state lives in the URL (?tab=…) — real navigation: shareable links,
  // browser forward/back. The memory tab additionally carries ?page=<slug>.
  const [sp, setSp] = useSearchParams();
  // Only known tabs count. Before, every unknown value fell through the
  // `|| "backlog"` — it only fires on null and "" —, and ?tab=workspace
  // showed an empty page instead of the workspace. A link someone types by
  // hand or brings along from an older version should land somewhere.
  const tab = (TABS as readonly string[]).includes(sp.get("tab") ?? "")
    ? (sp.get("tab") as TabKey)
    : "backlog";
  const setTab = (key: typeof tab) =>
    setSp(
      (prev) => {
        const n = new URLSearchParams(prev);
        n.set("tab", key);
        n.delete("sub"); // the sub-item belongs to the tab you are leaving
        if (key !== "memory") n.delete("page"); // wiki page only in the memory tab
        if (key !== "dateien") {
          n.delete("dir"); // folder and file only in the workspace tab
          n.delete("file");
        }
        return n;
      },
      { replace: false },
    );
  const [recTask, setRecTask] = useState<{ id: string; title: string } | null>(null);
  const closed = useConfigClosed();

  // What you set up once lives under the settings; what belongs together
  // lives under one tab. Old links land at the new place instead of on the
  // backlog — shared links and bookmarks should not run into empty space.
  useEffect(() => {
    const to = MOVED[tab];
    if (!to) return;
    setSp(
      (prev) => {
        const n = new URLSearchParams(prev);
        n.set("tab", to[0]);
        if (to[2] === "") n.delete(to[1]);
        else n.set(to[1], to[2]);
        return n;
      },
      { replace: true },
    );
  }, [tab, setSp]);

  if (agent.isLoading) return null;
  /* Not found means: not in the organisation this session works in. Most often
     after signing in again — ?weiter= brings back the old address, and the new
     session starts in the account's oldest seat — or after following a link
     into another organisation. A sentence with nothing to click is a dead end;
     the start page is not. */
  if (isNotFound(agent.error)) return <Navigate to="/agents" replace />;
  if (agent.isError || !agent.data) return <p className="danger-text">{t("agent.notFound")}</p>;
  const a = agent.data;

  return (
    <div>
      <div className="text-sm secondary mb-3">
        <Link to="/agents" style={{ color: "inherit" }}>
          {t("agent.breadcrumb")}
        </Link>{" "}
        / <b style={{ color: "var(--text-primary)", fontWeight: 500 }}>{a.display_name}</b>
      </div>

      <div className="flex items-center gap-3 mb-5 flex-wrap">
        <h1 className="page-title">{a.display_name}</h1>
        <AgentState agent={a} />
        <span className="muted text-xs mono">
          runtime: {a.runtime}
          {a.model && ` · ${a.model}`}
        </span>
        <span className="ml-auto" />
        <ZumGespraech agent={a} me={me} />
        <AgentActions agent={a} role={me.Role} />
      </div>

      <DraftBanner agent={a} />

      <CostBar
        agentId={a.id}
        budget={a.budget_usd}
        period={a.budget_period}
        spent={a.budget_spent_usd}
        pausedUntil={a.budget_paused_until}
      />

      {/* A seat with metadata only (FR-004) sees the record, the cost and the
          kill switch above — not the agent's work. */}
      {!atLeast(a.access, "view") ? (
        <MetaOnlyNotice agent={a} role={me.Role} />
      ) : (
        <>
      <Performance agentId={a.id} />

      <LintFindings
        agentId={a.id}
        excludeFile={tab === "einstellungen" && sp.get("sub") === "config" ? "HEARTBEAT.md" : undefined}
      />

      <div className="subnav mt-5">
        {(
          [
            ["backlog", t("agent.tabs.backlog")],
            ["recording", t("agent.tabs.recording")],
            ["akte", t("agent.tabs.record")],
            ["memory", t("agent.tabs.memory")],
            ["dateien", t("agent.tabs.files")],
            ["werkzeuge", t("agent.tabs.toolsSkills")],
            ["einstellungen", t("agent.tabs.settings")],
          ] as const
        )
          // The workspace shows what lies in the agent's home — only its
          // managers and security see that, not every role. The work record
          // follows the same thought one step further (spec/21): a
          // cost total says what was spent, a record says how someone
          // worked — controlling does not see it.
          .filter(([key]) => key !== "dateien" || canFiles(me.Role, a.access))
          .filter(([key]) => key !== "akte" || canRecord(me.Role, a.access))
          .map(([key, label]) => (
          <button
            key={key}
            onClick={() => {
              if (key === "recording") setRecTask(null);
              setTab(key);
            }}
            className={tab === key ? "active" : ""}
            aria-current={tab === key ? "page" : undefined}
          >
            {label}
          </button>
        ))}
      </div>

      {tab === "backlog" && (
        <Backlog
          agentId={a.id}
          phase={a.phase}
          canManage={canWork(me.Role, a.access)}
          canEditBoard={!closed && canManage(me.Role, a.access)}
          onShowRecording={(id, title) => {
            setRecTask({ id, title });
            setTab("recording");
          }}
        />
      )}
      {tab === "recording" && (
        <Recording agentId={a.id} taskFilter={recTask} onClearFilter={() => setRecTask(null)} />
      )}
      {tab === "akte" && canRecord(me.Role, a.access) && <WorkRecord agentId={a.id} />}
      {tab === "memory" && <Memories agentId={a.id} canManage={canManage(me.Role, a.access)} />}
      {tab === "dateien" && canFiles(me.Role, a.access) && (
        <>
          <AgentFiles agent={a} canWrite={canManage(me.Role, a.access)} />
          {/* The home store next to the file browser (spec/16): what the home
              weighs, that only this agent holds it, and the snapshots. */}
          <AgentHome agent={a} canWrite={canManage(me.Role, a.access)} />
        </>
      )}
      {tab === "werkzeuge" && (
        <AgentTooling
          agentId={a.id}
          canManage={canManage(me.Role, a.access)}
          canSecrets={canSecrets(me.Role, a.access, a.visibility)}
          canSetUp={canSetUpTargets(me.Role)}
        />
      )}
      {tab === "einstellungen" && (
        <AgentSettings
          agent={a}
          editable={canManage(me.Role, a.access)}
          canManage={canManage(me.Role, a.access)}
          canSecrets={canSecrets(me.Role, a.access, a.visibility)}
          isSecurity={me.Role === "security"}
          role={me.Role}
        />
      )}
        </>
      )}
    </div>
  );
}

/* The way from the console into the conversation with this agent. Offered only
   where one can be held: the team surface is on, the agent has been hired, is
   not stopped, and the thread says this seat may write to it (#440). */
function ZumGespraech({ agent: a, me }: { agent: Agent; me: Principal }) {
  const { t } = useTranslation();
  const moeglich = !!me.TeamSurface && !isDraft(a) && !a.killed;
  const thread = useQuery({
    queryKey: ["thread", a.id],
    queryFn: () => api<Verlauf>(`/agents/${a.id}/thread`),
    enabled: moeglich,
    retry: false,
  });
  if (!moeglich || !thread.data || !(thread.data.can_write ?? canManage(me.Role))) return null;
  return (
    <Link className="btn sm primary" to={`/team/${a.id}`}>
      {t("team.gespraech")}
    </Link>
  );
}

// Tools bundle what the agent works with: what it can do in the attached
// target systems, which of these MCP tools it may use and which
// Skills it pulls. As three separate tabs the question "what can the
