import { useCallback, useEffect, useRef, useState, type CSSProperties, type KeyboardEvent, type PointerEvent } from "react";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link, useSearchParams } from "react-router";
import { api, type Agent, type Department, type OrgChart, type Principal } from "../api";
import { mitPanel, type PanelKey } from "./panelAddress";
import { AgentFiles } from "../components/AgentFiles";
import { AgentHome } from "../components/AgentHome";
import { MetaOnlyNotice } from "../components/AgentAccess";
import Gesicht, { federfarbe, type Zustand } from "../components/Gesicht";
import { NavIcon } from "../components/navicons";
import { atLeast, canFiles, canManage, canRecord, canSecrets, canWork } from "../pages/agent/roles";
import { AgentActions, AgentState, DraftBanner } from "../pages/agent/Head";
import { AgentHref } from "../pages/agent/links";
import { AgentTooling } from "../pages/agent/Tooling";
import { AgentSettings } from "../pages/agent/Settings";
import { CostBar } from "../pages/agent/CostBar";
import { Performance } from "../pages/agent/Performance";
import { LintFindings } from "../pages/agent/LintFindings";
import { WorkRecord } from "../pages/agent/WorkRecord";
import { Backlog } from "../pages/agent/Backlog";
import { Recording } from "../pages/agent/Recording";
import { Memories } from "../pages/agent/Memories";

/* Everything about an agent, beside the conversation with it: who it is and how
 * it is set up, its tasks, files, memory, tools and what it did. The content is
 * the agent page's own tab components with the same access checks; this file
 * only arranges them in a column. The agent page stays, for the console and
 * for whoever wants the width.
 */

/* The agent page's addresses, as the panel names the same places. */
const VOM_REITER: Record<string, PanelKey> = {
  backlog: "aufgaben",
  recording: "aktivitaet",
  akte: "akte",
  memory: "gedaechtnis",
  dateien: "dateien",
  werkzeuge: "werkzeuge",
  einstellungen: "profil",
};

const BREITE = "covey.panel.width";
const MIN = 340;
const MAX = 760;
const grenzen = (b: number) => Math.min(MAX, Math.max(MIN, Math.round(b)));

function gemerkteBreite() {
  const b = Number(localStorage.getItem(BREITE));
  return b ? grenzen(b) : 440;
}

export default function AgentPanel({
  agent: a,
  me,
  panel,
  zustand,
  onClose,
}: {
  agent: Agent;
  me: Principal;
  panel: PanelKey;
  zustand: Zustand;
  onClose: () => void;
}) {
  const { t } = useTranslation();
  const [params, setParams] = useSearchParams();
  const [recTask, setRecTask] = useState<{ id: string; title: string } | null>(null);
  const zurueck = useRef<HTMLButtonElement>(null);

  const zeige = useCallback((ziel: PanelKey) => setParams((prev) => mitPanel(prev, ziel)), [setParams]);
  const href = useCallback(
    (search: string) => {
      const q = new URLSearchParams(search);
      const ziel = VOM_REITER[q.get("tab") ?? ""];
      if (!ziel) return search;
      const n = mitPanel(params, ziel);
      const sub = q.get("sub");
      if (sub) n.set("sub", sub);
      return `?${n}`;
    },
    [params],
  );

  /* On a narrow window the panel covers the conversation; the focus goes with
     it, to the way back. */
  useEffect(() => {
    if (window.matchMedia?.("(max-width: 900px)").matches) zurueck.current?.focus();
  }, []);

  /* The same conditions as the agent page. A seat with metadata only (FR-004)
     sees the profile, the cost and the kill switch — not the agent's work. */
  const sieht = atLeast(a.access, "view");
  const tabs = (
    [
      ["profil", t("agent.settings.profile"), true],
      ["aufgaben", t("team.panel.aufgaben"), sieht],
      ["dateien", t("agent.tabs.files"), sieht && canFiles(me.Role, a.access)],
      ["gedaechtnis", t("agent.tabs.memory"), sieht],
      ["werkzeuge", t("agent.tabs.toolsSkills"), sieht],
      ["aktivitaet", t("team.panel.aktivitaet"), sieht],
    ] as const
  ).filter(([, , darf]) => darf);
  const akte = sieht && canRecord(me.Role, a.access);
  const gewollt: PanelKey = panel === "akte" ? (akte ? "akte" : "aktivitaet") : panel;
  const offen: PanelKey = gewollt === "akte" || tabs.some(([k]) => k === gewollt) ? gewollt : "profil";
  const reiter = offen === "akte" ? "aktivitaet" : offen;

  const [breite, setBreite] = useState(gemerkteBreite);
  const merke = (b: number) => {
    const neu = grenzen(b);
    setBreite(neu);
    localStorage.setItem(BREITE, String(neu));
  };
  const ziehen = (e: PointerEvent<HTMLDivElement>) => {
    if (!e.currentTarget.hasPointerCapture(e.pointerId)) return;
    const panelRechts = e.currentTarget.parentElement!.getBoundingClientRect().right;
    merke(panelRechts - e.clientX);
  };
  const tasten = (e: KeyboardEvent) => {
    if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
    e.preventDefault();
    merke(breite + (e.key === "ArrowLeft" ? 24 : -24));
  };

  return (
    <aside
      className="tm-panel"
      aria-label={t("team.panel.titel", { name: a.display_name })}
      style={{ "--feder": federfarbe(a.slug), "--panel-breite": `${breite}px` } as CSSProperties}
    >
      <div
        className="tm-panel-griff"
        role="separator"
        aria-orientation="vertical"
        aria-label={t("team.panel.breite")}
        aria-valuenow={breite}
        aria-valuemin={MIN}
        aria-valuemax={MAX}
        tabIndex={0}
        onPointerDown={(e) => {
          e.preventDefault();
          e.currentTarget.setPointerCapture(e.pointerId);
        }}
        onPointerMove={ziehen}
        onKeyDown={tasten}
      />
      <div className="tm-panel-kopf">
        <button ref={zurueck} className="tm-knopf tm-panel-zurueck" onClick={onClose} aria-label={t("team.panel.zurueck")}>
          <NavIcon name="chevron" />
        </button>
        {/* Who this is about, where the conversation's head is covered. */}
        <span className="tm-panel-name" aria-hidden="true">
          {a.display_name}
        </span>
        <nav className="tm-panel-tabs">
          {tabs.map(([key, label]) => (
            <button
              key={key}
              className="tm-panel-tab"
              aria-current={reiter === key ? "page" : undefined}
              onClick={() => {
                if (key === "aktivitaet") setRecTask(null);
                zeige(key);
              }}
            >
              {label}
            </button>
          ))}
        </nav>
        <button className="tm-knopf tm-panel-zu" onClick={onClose} aria-label={t("team.panel.schliessen")} title={t("team.panel.schliessen")}>
          <NavIcon name="x" />
        </button>
      </div>

      <AgentHref.Provider value={href}>
        <div className="tm-panel-inhalt">
          {offen === "profil" && <Profil agent={a} me={me} zustand={zustand} />}
          {offen === "aufgaben" && (
            <Backlog
              agentId={a.id}
              phase={a.phase}
              canManage={canWork(me.Role, a.access)}
              canEditBoard={canManage(me.Role, a.access)}
              onShowRecording={(id, title) => {
                setRecTask({ id, title });
                zeige("aktivitaet");
              }}
            />
          )}
          {offen === "dateien" && (
            <>
              <AgentFiles agent={a} canWrite={canManage(me.Role, a.access)} />
              <AgentHome agent={a} canWrite={canManage(me.Role, a.access)} />
            </>
          )}
          {offen === "gedaechtnis" && <Memories agentId={a.id} canManage={canManage(me.Role, a.access)} />}
          {offen === "werkzeuge" && (
            <AgentTooling
              agentId={a.id}
              canManage={canManage(me.Role, a.access)}
              canSecrets={canSecrets(me.Role, a.access, a.visibility)}
            />
          )}
          {reiter === "aktivitaet" && (
            <>
              {akte && (
                <div className="subnav">
                  <button
                    className={offen === "aktivitaet" ? "active" : ""}
                    aria-pressed={offen === "aktivitaet"}
                    onClick={() => {
                      setRecTask(null);
                      zeige("aktivitaet");
                    }}
                  >
                    {t("agent.tabs.recording")}
                  </button>
                  <button className={offen === "akte" ? "active" : ""} aria-pressed={offen === "akte"} onClick={() => zeige("akte")}>
                    {t("agent.tabs.record")}
                  </button>
                </div>
              )}
              {offen === "akte" ? (
                <WorkRecord agentId={a.id} />
              ) : (
                <Recording agentId={a.id} taskFilter={recTask} onClearFilter={() => setRecTask(null)} />
              )}
            </>
          )}
        </div>
      </AgentHref.Provider>
    </aside>
  );
}

/* Who this is, what it costs, and how it is set up. */
function Profil({ agent: a, me, zustand }: { agent: Agent; me: Principal; zustand: Zustand }) {
  const { t } = useTranslation();
  const [params] = useSearchParams();
  const abteilungen = useQuery({
    queryKey: ["departments"],
    queryFn: () => api<Department[] | null>("/departments"),
    staleTime: 300_000,
  });
  const chart = useQuery({ queryKey: ["org-chart"], queryFn: () => api<OrgChart>("/org/chart"), staleTime: 300_000 });
  const abteilung = (abteilungen.data ?? []).find((d) => d.id === a.department_id)?.name;
  const owner = chart.data?.humans?.find((h) => h.id === a.owner_id);
  const zeilen: [string, string | undefined][] = [
    [t("hire.role"), a.job_title],
    [t("hire.department"), abteilung],
    [t("agent.settings.runtime"), a.runtime],
    [t("agent.settings.model"), a.model],
  ];

  return (
    <>
      <div className="tm-panel-person">
        <Gesicht schluessel={a.slug} zustand={zustand} groesse={104} />
        <h2>{a.display_name}</h2>
        <div className="tm-panel-stand">
          <AgentState agent={a} />
        </div>
        <div className="tm-panel-taten">
          <AgentActions agent={a} role={me.Role} />
        </div>
      </div>
      <dl className="tm-panel-daten">
        {zeilen.map(
          ([name, wert]) =>
            wert && (
              <div key={name}>
                <dt>{name}</dt>
                <dd>{wert}</dd>
              </div>
            ),
        )}
      </dl>
      {/* Who answers for it (FR-004); nobody is said once the chart is there. */}
      {(owner || (chart.data && !a.owner_id)) && (
        <p className="tm-panel-owner">
          {owner ? t("access.owner", { name: owner.display_name || owner.email }) : t("access.noOwner")}
        </p>
      )}
      <Link className="tm-panel-seite" to={`/agents/${a.id}`}>
        {t("team.panel.ganzeSeite")}
      </Link>

      <DraftBanner agent={a} />
      <CostBar
        agentId={a.id}
        budget={a.budget_usd}
        period={a.budget_period}
        spent={a.budget_spent_usd}
        pausedUntil={a.budget_paused_until}
      />
      {!atLeast(a.access, "view") ? (
        <MetaOnlyNotice agent={a} role={me.Role} />
      ) : (
        <>
          <Performance agentId={a.id} />
          <LintFindings agentId={a.id} excludeFile={params.get("sub") === "config" ? "HEARTBEAT.md" : undefined} />
          <AgentSettings
            agent={a}
            editable={canManage(me.Role, a.access)}
            canManage={canManage(me.Role, a.access)}
            canSecrets={canSecrets(me.Role, a.access, a.visibility)}
            isSecurity={me.Role === "security"}
            role={me.Role}
          />
        </>
      )}
    </>
  );
}
