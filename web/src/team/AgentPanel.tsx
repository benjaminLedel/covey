import { useLooks } from "../look";
import { useCallback, useEffect, useRef, useState, type CSSProperties, type KeyboardEvent, type PointerEvent } from "react";
import { useTranslation } from "react-i18next";
import { useSearchParams } from "react-router";
import { type Agent, type Principal } from "../api";
import { mitPanel, type PanelKey } from "./panelAddress";
import AgentProfil from "./AgentProfil";
import AgentAufgaben from "./AgentAufgaben";
import AgentBrowser from "./AgentBrowser";
import { AgentFiles } from "../components/AgentFiles";
import { AgentHome } from "../components/AgentHome";
import { federfarbe, type Zustand } from "../components/Gesicht";
import { NavIcon } from "../components/navicons";
import { atLeast, canFiles, canManage, canRecord, canSecrets, canSetUpTargets } from "../pages/agent/roles";
import { AgentHref } from "../pages/agent/links";
import { AgentTooling } from "../pages/agent/Tooling";
import { WorkRecord } from "../pages/agent/WorkRecord";
import { Recording } from "../pages/agent/Recording";
import { Memories } from "../pages/agent/Memories";

/* Everything about an agent, beside the conversation with it (#864): the
 * profile as one compact sheet, its tasks, files, memory, tools and what it
 * did. The profile and the tasks are written for this column; the other tabs
 * are the agent page's own components with the same access checks. The agent
 * page stays, for the console and for whoever wants the width.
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
const MIN = 320;
/* The sheet may take everything but what the conversation needs to be read in
   (#883); app.css has the same number. */
const GESPRAECH = 340;
/* The two widths the button in the tab row switches between; the handle
   sets any width in between. */
const SCHMAL = 440;
const BREIT = 640;
const grenzen = (b: number, platz = Infinity) => Math.max(MIN, Math.min(platz - GESPRAECH, Math.round(b)));

function gemerkteBreite() {
  const b = Number(localStorage.getItem(BREITE));
  return b ? grenzen(b) : SCHMAL;
}

export default function AgentPanel({
  agent: a,
  me,
  panel,
  zustand,
  aufgabe,
  onClose,
  onJump,
}: {
  agent: Agent;
  me: Principal;
  panel: PanelKey;
  zustand: Zustand;
  /** What the agent is working on right now. */
  aufgabe?: string;
  onClose: () => void;
  /** To the place in the conversation where a task stands. */
  onJump?: (taskId: string) => void;
}) {
  const { t } = useTranslation();
  const [params, setParams] = useSearchParams();
  const [recTask, setRecTask] = useState<{ id: string; title: string } | null>(null);
  const zurueck = useRef<HTMLButtonElement>(null);

  const zeige = useCallback(
    (ziel: PanelKey, sub?: string) =>
      setParams((prev) => {
        const n = mitPanel(prev, ziel);
        if (sub) n.set("sub", sub);
        return n;
      }),
    [setParams],
  );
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
  const akte = sieht && canRecord(me.Role, a.access);
  const tabs = (
    [
      ["profil", t("agent.settings.profile"), true],
      ["aufgaben", t("team.panel.aufgaben"), sieht],
      /* The live browser shows what the recording shows, only earlier (#887). */
      ["browser", t("liveBrowser.tab"), akte],
      ["dateien", t("agent.tabs.files"), sieht && canFiles(me.Role, a.access)],
      ["gedaechtnis", t("agent.tabs.memory"), sieht],
      ["werkzeuge", t("agent.tabs.toolsSkills"), sieht],
      ["aktivitaet", t("team.panel.aktivitaet"), sieht],
    ] as const
  ).filter(([, , darf]) => darf);
  const gewollt: PanelKey = panel === "akte" ? (akte ? "akte" : "aktivitaet") : panel;
  const offen: PanelKey = gewollt === "akte" || tabs.some(([k]) => k === gewollt) ? gewollt : "profil";
  const reiter = offen === "akte" ? "aktivitaet" : offen;

  const [breite, setBreite] = useState(gemerkteBreite);
  const blatt = useRef<HTMLElement>(null);
  const platz = () => blatt.current?.parentElement?.clientWidth || Infinity;
  const merke = (b: number) => {
    const neu = grenzen(b, platz());
    setBreite(neu);
    localStorage.setItem(BREITE, String(neu));
  };
  useLooks();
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
      ref={blatt}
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
        aria-valuemax={Number.isFinite(platz()) ? Math.max(MIN, platz() - GESPRAECH) : undefined}
        title={t("team.panel.breite")}
        tabIndex={0}
        onPointerDown={(e) => {
          e.preventDefault();
          e.currentTarget.setPointerCapture(e.pointerId);
        }}
        onPointerMove={ziehen}
        onDoubleClick={() => merke(SCHMAL)}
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
        <button
          className="tm-knopf tm-panel-weit"
          onClick={() => merke(breite > (SCHMAL + BREIT) / 2 ? SCHMAL : BREIT)}
          aria-label={t(breite > (SCHMAL + BREIT) / 2 ? "team.panel.schmaler" : "team.panel.breiter")}
          title={t(breite > (SCHMAL + BREIT) / 2 ? "team.panel.schmaler" : "team.panel.breiter")}
        >
          <NavIcon name={breite > (SCHMAL + BREIT) / 2 ? "narrow" : "wide"} />
        </button>
        <button className="tm-knopf tm-panel-zu" onClick={onClose} aria-label={t("team.panel.schliessen")} title={t("team.panel.schliessen")}>
          <NavIcon name="x" />
        </button>
      </div>

      <AgentHref.Provider value={href}>
        <div className="tm-panel-inhalt">
          {offen === "profil" && (
            <AgentProfil agent={a} me={me} zustand={zustand} aufgabe={aufgabe} sub={params.get("sub")} zeige={zeige} />
          )}
          {offen === "aufgaben" && (
            <AgentAufgaben
              agent={a}
              me={me}
              alle={params.get("sub") === "alle"}
              zeigeAlle={(an) => zeige("aufgaben", an ? "alle" : undefined)}
              onJump={onJump}
              onShowRecording={(id, title) => {
                setRecTask({ id, title });
                zeige("aktivitaet");
              }}
            />
          )}
          {offen === "browser" && <AgentBrowser agent={a} zustand={zustand} darfGeben={canManage(me.Role, a.access)} darfFreischalten={canSetUpTargets(me.Role)} />}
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
              canSetUp={canSetUpTargets(me.Role)}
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
