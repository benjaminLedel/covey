import { useState, type ReactNode } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link } from "react-router";
import {
  api,
  patch,
  put,
  type Agent,
  type AgentSystem,
  type ConfigVersion,
  type CostSummary,
  type Department,
  type Guardrail,
  type HeartbeatStatus,
  type OrgChart,
  type Principal,
} from "../api";
import { MetaOnlyNotice } from "../components/AgentAccess";
import { ConfigSourceLine, useConfigClosed } from "../components/ConfigSource";
import { BirdEditor, randomLook } from "../components/BirdEditor";
import Gesicht, { vollerLook, type Zustand } from "../components/Gesicht";
import { Markdown } from "../components/Markdown";
import { NavIcon } from "../components/navicons";
import { fmtDelta, fmtUSD } from "../format";
import { atLevel, useLevel } from "../level";
import type { Look } from "../look";
import { AufRechner, useHost } from "./Rechner";
import { AnmeldungenListe } from "./Anmeldungen";
import { PostfachInhalt, usePostfach } from "./Postfach";
import Selbst from "./Selbst";
import { WalletInhalt, useWallet } from "./Wallet";
import { HinweiseInhalt, useHinweise } from "./Hinweise";
import { atLeast, canLogins, canManage, canSecrets } from "../pages/agent/roles";
import { AgentActions, AgentState, DraftBanner } from "../pages/agent/Head";
import { CostBar } from "../pages/agent/CostBar";
import { Performance } from "../pages/agent/Performance";
import { agentLintQuery, LintFindings } from "../pages/agent/LintFindings";
import { AgentSettingsPane, settingsSubs } from "../pages/agent/Settings";

import { usePersonal } from "../personal";

/* The agent on one sheet, in plain language (#864): who it is, what it is
 * told to do, how it works, what it reaches, what it does by itself and what
 * it may do. Each section is a view onto what configures the agent — SOUL.md,
 * PLAYBOOKS.md, ACCESS.md, HEARTBEAT.md, the guard rails — and a change made
 * here is a change to that file, saved as a new version.
 *
 * What the sheet has no line for stays one step away, by the person's level:
 * the areas of the agent's settings open inside the panel, one at a time. */

/* ── PLAYBOOKS.md as a list of ways of working ─────────────────────────────
   A way of working is a section under a second-level heading. Fenced code is
   skipped, so a "## " inside an example does not split a section. */
type Abschnitt = { titel: string; von: number; bis: number };

export function arbeitsweisen(text: string): Abschnitt[] {
  const zeilen = text.split("\n");
  const out: Abschnitt[] = [];
  let zaun = false;
  zeilen.forEach((z, i) => {
    if (/^\s*(```|~~~)/.test(z)) zaun = !zaun;
    if (zaun) return;
    const m = /^(#{1,2})\s+(.+?)\s*$/.exec(z);
    if (!m) return;
    const letzte = out[out.length - 1];
    if (letzte && letzte.bis < 0) letzte.bis = i;
    if (m[1] === "##") out.push({ titel: m[2], von: i, bis: -1 });
  });
  const letzte = out[out.length - 1];
  if (letzte && letzte.bis < 0) letzte.bis = zeilen.length;
  return out;
}

export function ohneAbschnitt(text: string, a: Abschnitt): string {
  const zeilen = text.split("\n");
  zeilen.splice(a.von, a.bis - a.von);
  return zeilen.join("\n").replace(/\n{3,}/g, "\n\n");
}

export function mitAbschnitt(text: string, titel: string, inhalt: string): string {
  const kopf = text.trim() === "" ? "# Playbooks" : text.trimEnd();
  return `${kopf}\n\n## ${titel.trim()}\n\n${inhalt.trim()}\n`;
}

/** What stands under the heading of a way of working. */
export function abschnittText(text: string, a: Abschnitt): string {
  return text.split("\n").slice(a.von + 1, a.bis).join("\n").trim();
}

/** The section rewritten where it stands; everything around it stays. */
export function mitGeaendertem(text: string, a: Abschnitt, titel: string, inhalt: string): string {
  const zeilen = text.split("\n");
  zeilen.splice(a.von, a.bis - a.von, `## ${titel.trim()}`, "", ...inhalt.trim().split("\n"), "");
  return zeilen.join("\n");
}

/* ── ACCESS.md and HEARTBEAT.md: one line per entry ──────────────────────── */

/** ACCESS.md without the line that names this system. The browser every agent
 *  has (#949): taking it away has to be said. */
export function ohneZugang(text: string, system: string): string {
  const rest = text
    .split("\n")
    .filter((z) => {
      const m = /^\s*-?\s*system:\s*(\S+)/.exec(z);
      return !m || m[1].replace(/,$/, "") !== system;
    })
    .join("\n");
  return system === "browser" ? `${rest.trimEnd()}${rest.trim() ? "\n" : ""}- system: browser scope: none\n` : rest;
}

/** The line of HEARTBEAT.md that carries this title — only where exactly one
 *  does, so removing it cannot take the wrong one. */
export function taktZeile(text: string, name: string): number {
  const treffer: number[] = [];
  text.split("\n").forEach((z, i) => {
    const p = z.indexOf(name);
    /* The title is a value: a key stands before it, and after it the line
       ends or the next key begins. */
    if (p < 0 || !/\S:\s*$/.test(z.slice(0, p))) return;
    const nach = z.slice(p + name.length);
    if (/^\s*$/.test(nach) || /^\s+\S+:(\s|$)/.test(nach)) treffer.push(i);
  });
  return treffer.length === 1 ? treffer[0] : -1;
}

/** The heading a file opens with repeats the section's title. */
const ohneTitel = (text: string) => text.replace(/^\s*#\s[^\n]*\n+/, "");

function takt(hb: HeartbeatStatus, t: (k: string, o?: Record<string, unknown>) => string, lang: string) {
  if (hb.every_seconds) return t("agent.heartbeat.schedule_interval", { delta: fmtDelta(hb.every_seconds * 1000) });
  const next = new Date(hb.next_run);
  const time = isNaN(next.getTime())
    ? (hb.daily_at ?? "")
    : next.toLocaleTimeString(lang, { hour: "2-digit", minute: "2-digit" });
  return t("agent.heartbeat.schedule_daily", { time });
}

export default function AgentProfil({
  agent: a,
  me,
  zustand,
  aufgabe,
  sub,
  zeige,
}: {
  agent: Agent;
  me: Principal;
  zustand: Zustand;
  /** What the agent is working on right now, as the conversation knows it. */
  aufgabe?: string;
  /** An area of the settings opened inside the profile (?sub=…). */
  sub: string | null;
  zeige: (panel: "profil" | "aufgaben" | "werkzeuge", sub?: string) => void;
}) {
  const { t } = useTranslation();
  const level = useLevel();
  const sieht = atLeast(a.access, "view");
  const darf = canManage(me.Role, a.access);
  /* What the sheet writes stands in files, and those may come from a
     repository (#915). Where the agent runs does not. */
  const schreibt = !useConfigClosed() && darf;
  const geheim = canSecrets(me.Role, a.access, a.visibility);
  const personal = usePersonal();
  const bereiche = settingsSubs(t as never, darf, geheim, personal);
  const [mehr, setMehr] = useState(false);

  /* An area of the settings, opened from the list below or by a link. An
     address that names one is honoured on every level — a finding that points
     to the schedule must not lead to a page without it. */
  const bereich = sieht ? bereiche.find(([k]) => k === sub) : undefined;
  if (bereich) {
    return (
      <div className="tm-prof-bereich">
        <button className="tm-prof-zurueck" onClick={() => zeige("profil")}>
          <NavIcon name="chevron" />
          {t("team.profil.zurueck")}
        </button>
        <h3>{bereich[1]}</h3>
        <AgentSettingsPane
          sub={bereich[0]}
          agent={a}
          editable={darf}
          canManage={darf}
          canSecrets={geheim}
          isSecurity={me.Role === "security"}
          role={me.Role}
        />
      </div>
    );
  }

  return (
    <div className="tm-prof">
      <div className="tm-panel-person">
        <Vogel agent={a} zustand={zustand} darf={schreibt} />
        <h2>{a.display_name}</h2>
        <div className="tm-panel-stand">
          <AgentState agent={a} />
        </div>
        {aufgabe && sieht && (
          <button className="tm-prof-aufgabe" onClick={() => zeige("aufgaben")}>
            <span>{aufgabe}</span>
            <NavIcon name="chevron" />
          </button>
        )}
      </div>

      <ConfigSourceLine />
      <DraftBanner agent={a} />
      <Daten agent={a} darf={darf} />

      {!sieht ? (
        <MetaOnlyNotice agent={a} role={me.Role} />
      ) : (
        <>
          {atLevel(level, "standard") && <LintFindings agentId={a.id} />}
          <Blatt agent={a} darf={schreibt} anmeldungen={canLogins(me.Role, a.access)} zeige={zeige} />
          {atLevel(level, "standard") && <Performance agentId={a.id} />}
          {atLevel(level, "tech") && (
            <CostBar
              agentId={a.id}
              budget={a.budget_usd}
              period={a.budget_period}
              spent={a.budget_spent_usd}
              pausedUntil={a.budget_paused_until}
            />
          )}
          {/* Everything else the agent can be set to. Listed on the technical
              level, behind one quiet link on the standard one. */}
          {level === "standard" && !mehr && (
            <button className="tm-prof-link leise" onClick={() => setMehr(true)}>
              {t("team.profil.weitere")}
            </button>
          )}
          {(level === "tech" || (level === "standard" && mehr)) && (
            <section className="tm-sekt">
              <div className="tm-sekt-kopf">
                <h3>{t("team.profil.erweitert")}</h3>
              </div>
              <div className="tm-sekt-liste">
                {bereiche.map(([key, label]) => (
                  <button key={key} className="tm-sekt-zeile nav" onClick={() => zeige("profil", key)}>
                    <span>{label}</span>
                    <NavIcon name="chevron" />
                  </button>
                ))}
              </div>
              {level === "tech" && (
                <Link className="tm-prof-link leise" to={`/agents/${a.id}`}>
                  {t("team.panel.ganzeSeite")}
                </Link>
              )}
            </section>
          )}
        </>
      )}

      <div className="tm-prof-fuss">
        <AgentActions agent={a} role={me.Role} />
      </div>
    </div>
  );
}

/* The bird, and the way to another one. What is being chosen is drawn at once
   and stored on "save". */
function Vogel({ agent: a, zustand, darf }: { agent: Agent; zustand: Zustand; darf: boolean }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [look, setLook] = useState<Look | null>(null);
  const save = useMutation({
    mutationFn: () => patch<Agent>(`/agents/${a.id}/profile`, { look }),
    onSuccess: () => {
      void qc.invalidateQueries({ queryKey: ["agent", a.id] });
      void qc.invalidateQueries({ queryKey: ["agents"] });
      setLook(null);
    },
  });
  if (!darf) return <Gesicht schluessel={a.slug} zustand={zustand} groesse={108} />;
  if (!look) {
    return (
      <button
        type="button"
        className="bird-open"
        title={t("bird.change")}
        aria-label={t("bird.change")}
        onClick={() => {
          save.reset();
          setLook(a.look ?? {});
        }}
      >
        <Gesicht schluessel={a.slug} zustand={zustand} groesse={108} />
        <NavIcon name="edit" />
      </button>
    );
  }
  return (
    <>
      <Gesicht schluessel={a.slug} look={look} groesse={108} />
      <div className="bird-panel">
        <BirdEditor slug={a.slug} look={look} onChange={setLook} />
        <div className="bird-acts">
          <button type="button" className="btn sm" onClick={() => setLook(randomLook(vollerLook(a.slug, look)))}>
            {t("bird.shuffle")}
          </button>
          <button type="button" className="btn sm" disabled={Object.keys(look).length === 0} onClick={() => setLook({})}>
            {t("bird.reset")}
          </button>
        </div>
        {save.isError && <div className="danger-text text-xs">{(save.error as Error).message}</div>}
        <div className="bird-acts">
          <button type="button" className="btn" onClick={() => setLook(null)}>
            {t("team.abbrechen")}
          </button>
          <button type="button" className="btn primary" disabled={save.isPending} onClick={() => save.mutate()}>
            {t("team.profil.speichern")}
          </button>
        </div>
      </div>
    </>
  );
}

/* Role, who answers for it, where it runs, what it thinks with, what it cost. */
function Daten({ agent: a, darf }: { agent: Agent; darf: boolean }) {
  const { t } = useTranslation();
  const level = useLevel();
  const personal = usePersonal();
  const sieht = atLeast(a.access, "view");
  const abteilungen = useQuery({
    queryKey: ["departments"],
    queryFn: () => api<Department[] | null>("/departments"),
    staleTime: 300_000,
  });
  const chart = useQuery({ queryKey: ["org-chart"], queryFn: () => api<OrgChart>("/org/chart"), staleTime: 300_000 });
  const ort = useQuery({
    queryKey: ["placement", a.id],
    queryFn: () => api<{ runner_name?: string; live: boolean }>(`/agents/${a.id}/placement`),
    enabled: level === "tech" && sieht,
    retry: false,
  });
  const host = useHost(a.id, sieht);
  const kosten = useQuery({
    queryKey: ["cost", a.id],
    queryFn: () => api<CostSummary>(`/agents/${a.id}/cost`),
    retry: false,
  });
  const abteilung = (abteilungen.data ?? []).find((d) => d.id === a.department_id)?.name;
  const owner = chart.data?.humans?.find((h) => h.id === a.owner_id);
  const rolle = [...new Set([a.job_title, abteilung].filter(Boolean))].join(", ");
  const deckel = a.budget_usd > 0 && a.budget_spent_usd !== undefined;
  const anteil = deckel ? Math.min(100, Math.round((a.budget_spent_usd! / a.budget_usd) * 100)) : 0;

  const zeilen: [string, ReactNode][] = [];
  if (rolle) zeilen.push([t("hire.role"), rolle]);
  /* Who answers for it (FR-004); nobody is said once the chart is there. */
  if (!personal && (owner || (chart.data && !a.owner_id))) {
    zeilen.push([t("team.profil.zustaendig"), owner ? owner.display_name || owner.email : t("team.profil.niemand")]);
  }
  if (host.data?.computer) {
    /* Said on every level: whether the agent answers depends on it. */
    zeilen.push([
      t("team.profil.laeuftAuf"),
      <AufRechner agentId={a.id} name={a.display_name} host={host.data} darf={darf} />,
    ]);
  } else if (level === "tech" && ort.data?.runner_name) {
    zeilen.push([t(ort.data.live ? "team.profil.laeuftAuf" : "team.profil.liefAuf"), ort.data.runner_name]);
  }
  if (atLevel(level, "standard")) {
    const modell = a.model || t("team.profil.modellStandard");
    zeilen.push([t("team.profil.modell"), level === "tech" ? `${a.runtime} · ${modell}` : modell]);
  }
  if (deckel) {
    zeilen.push([
      t(a.budget_period === "month" ? "team.profil.monat" : "team.profil.budget"),
      <span className="tm-prof-meter" key="m">
        <span
          className={`tm-prof-balken${anteil >= 80 ? " hoch" : ""}`}
          role="img"
          aria-label={t("team.profil.anteil", { n: anteil })}
        >
          <i style={{ width: `${anteil}%` }} />
        </span>
        {t("team.profil.von", { spent: fmtUSD(a.budget_spent_usd!), cap: fmtUSD(a.budget_usd) })}
      </span>,
    ]);
  } else if (kosten.data) {
    zeilen.push([t("team.profil.bisher"), fmtUSD(kosten.data.total_usd)]);
  }
  if (zeilen.length === 0) return null;
  return (
    <dl className="tm-panel-daten">
      {zeilen.map(([name, wert]) => (
        <div key={name}>
          <dt>{name}</dt>
          <dd>{wert}</dd>
        </div>
      ))}
    </dl>
  );
}

function Sektion({ titel, aktion, children }: { titel: string; aktion?: ReactNode; children: ReactNode }) {
  return (
    <section className="tm-sekt" aria-label={titel}>
      <div className="tm-sekt-kopf">
        <h3>{titel}</h3>
        {aktion}
      </div>
      {children}
    </section>
  );
}

/* The four sections that are files, the guard rails, and the version. */
function Blatt({
  agent: a,
  darf,
  anmeldungen,
  zeige,
}: {
  agent: Agent;
  darf: boolean;
  /** May store the logins the agent signs in with. */
  anmeldungen: boolean;
  zeige: (panel: "profil" | "aufgaben" | "werkzeuge", sub?: string) => void;
}) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const level = useLevel();
  const personal = usePersonal();
  const name = a.display_name;
  const cfg = useQuery({
    queryKey: ["config", a.id],
    queryFn: () => api<ConfigVersion>(`/agents/${a.id}/config`),
    retry: false,
  });
  const systeme = useQuery({
    queryKey: ["agent-systems", a.id],
    queryFn: () => api<AgentSystem[]>(`/agents/${a.id}/systems`),
    retry: false,
  });
  const takte = useQuery({
    queryKey: ["heartbeats", a.id],
    queryFn: () => api<HeartbeatStatus[]>(`/agents/${a.id}/heartbeats`),
    retry: false,
  });
  const regeln = useQuery({
    queryKey: ["guardrails"],
    queryFn: () => api<Guardrail[] | null>("/guardrails"),
    retry: false,
    staleTime: 60_000,
  });
  const files = cfg.data?.files ?? {};
  const speichern = useMutation({
    mutationFn: (geaendert: Record<string, string>) =>
      put<ConfigVersion>(`/agents/${a.id}/config`, { files: { ...files, ...geaendert } }),
    onSuccess: (config) => {
      qc.setQueryData(["config", a.id], config);
      qc.invalidateQueries({ queryKey: ["agent-tools", a.id] });
      qc.invalidateQueries({ queryKey: ["agent-systems", a.id] });
      qc.invalidateQueries({ queryKey: ["egress", "agent", a.id] });
      qc.invalidateQueries({ queryKey: ["heartbeats", a.id] });
      qc.invalidateQueries({ queryKey: agentLintQuery(a.id).queryKey });
      setOffen(null);
    },
  });
  /* One thing is edited at a time: which, and what is typed into it. */
  const [offen, setOffen] = useState<null | "auftrag" | "weg" | `weg:${number}` | "takt">(null);
  /* The way of working whose text is unfolded for reading. */
  const [liest, setLiest] = useState<number | null>(null);
  const [text, setText] = useState("");
  const [titel, setTitel] = useState("");
  const [rhythmus, setRhythmus] = useState<"alle" | "taeglich">("taeglich");
  const [wert, setWert] = useState("09:00");
  const [fort, setFort] = useState<string | null>(null);
  const [ganz, setGanz] = useState(false);
  const [neueAnmeldung, setNeueAnmeldung] = useState(false);
  const [walletOffen, setWalletOffen] = useState(false);
  const geld = useWallet(a.id).data;
  const [postOffen, setPostOffen] = useState(false);
  const post = usePostfach(a.id).data;
  const [hinweiseOffen, setHinweiseOffen] = useState(false);
  const hinweise = useHinweise(a.id).data;
  const [roh, setRoh] = useState(false);
  const oeffne = (was: typeof offen, anfang = "", name = "") => {
    speichern.reset();
    setText(anfang);
    setTitel(name);
    setLiest(null);
    setFort(null);
    setOffen(was);
  };
  /* Removing asks once, in the row itself. */
  const entfernen = (key: string, tun: () => void) =>
    fort === key ? (
      <button
        className="tm-prof-link gefahr"
        disabled={speichern.isPending}
        onClick={() => {
          setFort(null);
          tun();
        }}
      >
        {t("team.profil.wirklich")}
      </button>
    ) : (
      <button
        className="tm-sekt-knopf"
        aria-label={t("conversation.remove")}
        title={t("conversation.remove")}
        onClick={() => setFort(key)}
      >
        <NavIcon name="trash" />
      </button>
    );
  const knoepfe = (bereit: boolean, tun: () => void) => (
    <div className="tm-sekt-knoepfe">
      <button className="btn primary sm" disabled={!bereit || speichern.isPending} onClick={tun}>
        {t("team.profil.speichern")}
      </button>
      <button className="btn sm" onClick={() => setOffen(null)}>
        {t("team.abbrechen")}
      </button>
    </div>
  );

  /* A way of working in two fields, new or an existing one. */
  const wegFelder = (geaendert: boolean, tun: () => void) => (
    <>
      <input
        className="tm-prof-feld"
        aria-label={t("team.profil.wegTitel")}
        placeholder={t("team.profil.wegTitel")}
        value={titel}
        onChange={(e) => setTitel(e.target.value)}
        autoFocus
      />
      <textarea
        className="tm-prof-feld"
        aria-label={t("team.profil.wegText", { name })}
        placeholder={t("team.profil.wegText", { name })}
        rows={Math.min(16, Math.max(4, text.split("\n").length + 1))}
        value={text}
        onChange={(e) => setText(e.target.value)}
      />
      {knoepfe(geaendert && !!titel.trim() && !!text.trim(), tun)}
    </>
  );

  if (cfg.isLoading) return <p className="tm-leise">{t("common.loading")}</p>;

  const soul = files["SOUL.md"] ?? "";
  const playbooks = files["PLAYBOOKS.md"] ?? "";
  const access = files["ACCESS.md"] ?? "";
  const heartbeat = files["HEARTBEAT.md"] ?? "";
  const wege = arbeitsweisen(playbooks);
  const zugaenge = (systeme.data ?? []).filter((s) => s.access);
  const gilt = (regeln.data ?? []).filter((r) => r.enabled && (r.scope_level !== "agent" || r.agent_id === a.id));
  const fragt = gilt.filter((r) => r.rule_type === "require_approval").map((r) => r.pattern);
  const gesperrt = gilt.filter((r) => r.rule_type.startsWith("deny")).map((r) => r.pattern);

  const taktSpeichern = () => {
    const plan = rhythmus === "alle" ? `alle: ${wert}` : `täglich: ${wert}`;
    const eins = (s: string) => s.replace(/\s+/g, " ").trim();
    const zeile = `- ${plan} titel: ${eins(titel)} aufgabe: ${eins(text)}`;
    speichern.mutate({ "HEARTBEAT.md": `${heartbeat.trimEnd()}${heartbeat.trim() ? "\n" : ""}${zeile}\n` });
  };

  return (
    <>
      {roh && level === "tech" ? (
        <Sektion
          titel="SOUL.md"
          aktion={
            <button className="tm-prof-link" onClick={() => setRoh(false)}>
              {t("team.profil.alsFormular")}
            </button>
          }
        >
          <pre className="tm-prof-roh">{soul || t("team.profil.leer")}</pre>
          <h3>ACCESS.md</h3>
          <pre className="tm-prof-roh">{access || t("team.profil.leer")}</pre>
          <h3>HEARTBEAT.md</h3>
          <pre className="tm-prof-roh">{heartbeat || t("team.profil.leer")}</pre>
          {darf && (
            <button className="tm-prof-link" onClick={() => zeige("profil", "config")}>
              {t("team.profil.dateienAendern")}
            </button>
          )}
        </Sektion>
      ) : (
        <>
          <Sektion
            titel={t("team.profil.auftrag")}
            aktion={
              darf && offen !== "auftrag" ? (
                <button
                  className="tm-sekt-knopf"
                  aria-label={t("team.profil.aendern")}
                  title={t("team.profil.aendern")}
                  onClick={() => oeffne("auftrag", soul)}
                >
                  <NavIcon name="edit" />
                </button>
              ) : null
            }
          >
            {offen === "auftrag" ? (
              <>
                <textarea
                  className="tm-prof-feld"
                  aria-label={t("team.profil.auftrag")}
                  rows={Math.min(20, Math.max(6, text.split("\n").length + 1))}
                  value={text}
                  onChange={(e) => setText(e.target.value)}
                  autoFocus
                />
                {knoepfe(text !== soul, () => speichern.mutate({ "SOUL.md": text }))}
              </>
            ) : soul.trim() ? (
              <>
                <div className={`tm-prof-text${ganz ? "" : " kurz"}`}>
                  <Markdown text={ohneTitel(soul)} />
                </div>
                {soul.length > 420 && (
                  <button className="tm-prof-link leise" onClick={() => setGanz((v) => !v)}>
                    {t(ganz ? "team.profil.weniger" : "team.profil.mehr")}
                  </button>
                )}
              </>
            ) : (
              <p className="tm-prof-hinweis">{t("team.profil.auftragLeer")}</p>
            )}
          </Sektion>

          <Sektion
            titel={t("team.profil.arbeitsweisen")}
            aktion={
              darf && offen !== "weg" ? (
                <button className="tm-prof-link" onClick={() => oeffne("weg")}>
                  {t("conversation.add")}
                </button>
              ) : null
            }
          >
            {wege.length > 0 ? (
              <div className="tm-sekt-liste">
                {wege.map((w) =>
                  offen === `weg:${w.von}` ? (
                    <div key={`${w.von}:${w.titel}`} className="tm-sekt-form">
                      {wegFelder(
                        titel.trim() !== w.titel || text.trim() !== abschnittText(playbooks, w),
                        () => speichern.mutate({ "PLAYBOOKS.md": mitGeaendertem(playbooks, w, titel, text) }),
                      )}
                    </div>
                  ) : (
                    <div key={`${w.von}:${w.titel}`} className="tm-sekt-weg">
                      <div className="tm-sekt-zeile">
                        <span>
                          <button
                            className="tm-sekt-titel"
                            aria-expanded={liest === w.von}
                            onClick={() => setLiest((v) => (v === w.von ? null : w.von))}
                          >
                            {w.titel}
                          </button>
                        </span>
                        {darf && (
                          <button
                            className="tm-sekt-knopf"
                            aria-label={t("team.profil.aendern")}
                            title={t("team.profil.aendern")}
                            onClick={() => oeffne(`weg:${w.von}`, abschnittText(playbooks, w), w.titel)}
                          >
                            <NavIcon name="edit" />
                          </button>
                        )}
                        {darf && entfernen(`weg:${w.von}`, () => speichern.mutate({ "PLAYBOOKS.md": ohneAbschnitt(playbooks, w) }))}
                      </div>
                      {liest === w.von && (
                        <div className="tm-prof-text">
                          <Markdown text={abschnittText(playbooks, w)} />
                        </div>
                      )}
                    </div>
                  ),
                )}
              </div>
            ) : playbooks.trim() ? (
              /* A file without sections is shown as it is written. */
              <div className="tm-prof-text kurz">
                <Markdown text={ohneTitel(playbooks)} />
              </div>
            ) : (
              offen !== "weg" && <p className="tm-prof-hinweis">{t("team.profil.arbeitsweisenLeer")}</p>
            )}
            {offen === "weg" &&
              wegFelder(true, () => speichern.mutate({ "PLAYBOOKS.md": mitAbschnitt(playbooks, titel, text) }))}
          </Sektion>

          <Sektion
            titel={t("team.profil.zugaenge")}
            aktion={
              <button className="tm-prof-link" onClick={() => zeige("werkzeuge")}>
                {t(darf ? "team.profil.verbinden" : "team.profil.ansehen")}
              </button>
            }
          >
            {zugaenge.length > 0 ? (
              <div className="tm-sekt-liste">
                {zugaenge.map((s) => (
                  <div key={s.name} className="tm-sekt-zeile">
                    <span>
                      {s.label || s.name}
                      {level === "tech" && s.label && s.label !== s.name && <small className="mono">{s.name}</small>}
                    </span>
                    {atLevel(level, "standard") && (s.scopes ?? []).length > 0 && (
                      <span className="tm-prof-stufe">{s.scopes!.join(", ")}</span>
                    )}
                    {darf && entfernen(`zugang:${s.name}`, () => speichern.mutate({ "ACCESS.md": ohneZugang(access, s.name) }))}
                  </div>
                ))}
              </div>
            ) : (
              <p className="tm-prof-hinweis">{t("team.profil.zugaengeLeer", { name })}</p>
            )}
            <p className="tm-prof-hinweis">{t("team.profil.zugaengeHinweis", { name })}</p>
          </Sektion>

          {anmeldungen && (
            <Sektion
              titel={t("logins.title")}
              aktion={
                <button className="tm-prof-link" onClick={() => setNeueAnmeldung(true)}>
                  {t("conversation.add")}
                </button>
              }
            >
              <AnmeldungenListe agentId={a.id} name={name} neu={neueAnmeldung} onNeu={setNeueAnmeldung} entfernen={entfernen} />
            </Sektion>
          )}

          {hinweise && (
            <Sektion
              titel={t("notices.title")}
              aktion={
                <button className="tm-prof-link" onClick={() => setHinweiseOffen(true)}>
                  {t(hinweise.on ? "notices.change" : "notices.turnOn")}
                </button>
              }
            >
              <HinweiseInhalt agentId={a.id} name={name} daten={hinweise} offen={hinweiseOffen} onOffen={setHinweiseOffen} />
            </Sektion>
          )}

          {post && (
            <Sektion
              titel={t("mailbox.title")}
              aktion={
                post.may_change && !post.mailbox ? (
                  <button className="tm-prof-link" onClick={() => setPostOffen(true)}>
                    {t("mailbox.set")}
                  </button>
                ) : null
              }
            >
              <PostfachInhalt agentId={a.id} name={name} daten={post} offen={postOffen} onOffen={setPostOffen} entfernen={entfernen} />
            </Sektion>
          )}

          {geld && (geld.provider || geld.wallet || geld.purchases.length > 0) && (
            <Sektion
              titel={t("wallet.title")}
              aktion={
                geld.may_change && geld.provider && !geld.wallet ? (
                  <button className="tm-prof-link" onClick={() => setWalletOffen(true)}>
                    {t("wallet.set")}
                  </button>
                ) : null
              }
            >
              <WalletInhalt agentId={a.id} name={name} daten={geld} offen={walletOffen} onOffen={setWalletOffen} entfernen={entfernen} />
            </Sektion>
          )}

          <Sektion
            titel={t("team.profil.regelmaessig")}
            aktion={
              darf && offen !== "takt" ? (
                <button
                  className="tm-prof-link"
                  onClick={() => {
                    oeffne("takt");
                    setRhythmus("taeglich");
                    setWert("09:00");
                  }}
                >
                  {t("conversation.add")}
                </button>
              ) : null
            }
          >
            {(takte.data ?? []).length > 0 ? (
              <div className="tm-sekt-liste">
                {(takte.data ?? []).map((hb) => {
                  const zeile = hb.source === "system" ? -1 : taktZeile(heartbeat, hb.name);
                  return (
                    <div key={hb.name} className="tm-sekt-zeile">
                      <span>
                        {hb.name}
                        <small>
                          {takt(hb, t as never, i18n.language)}
                          {hb.source === "system" && ` · ${t("team.profil.vonCovey")}`}
                        </small>
                      </span>
                      {darf &&
                        zeile >= 0 &&
                        entfernen(`takt:${hb.name}`, () =>
                          speichern.mutate({
                            "HEARTBEAT.md": heartbeat
                              .split("\n")
                              .filter((_, i) => i !== zeile)
                              .join("\n"),
                          }),
                        )}
                    </div>
                  );
                })}
              </div>
            ) : (
              offen !== "takt" && <p className="tm-prof-hinweis">{t("team.profil.regelmaessigLeer", { name })}</p>
            )}
            {offen === "takt" && (
              <>
                <input
                  className="tm-prof-feld"
                  aria-label={t("team.profil.taktTitel")}
                  placeholder={t("team.profil.taktTitel")}
                  value={titel}
                  onChange={(e) => setTitel(e.target.value)}
                  autoFocus
                />
                <textarea
                  className="tm-prof-feld"
                  aria-label={t("team.profil.taktAufgabe")}
                  placeholder={t("team.profil.taktAufgabe")}
                  rows={3}
                  value={text}
                  onChange={(e) => setText(e.target.value)}
                />
                <div className="tm-prof-takt">
                  <select
                    aria-label={t("team.profil.taktWann")}
                    value={rhythmus === "taeglich" ? "taeglich" : wert}
                    onChange={(e) => {
                      if (e.target.value === "taeglich") {
                        setRhythmus("taeglich");
                        setWert("09:00");
                      } else {
                        setRhythmus("alle");
                        setWert(e.target.value);
                      }
                    }}
                  >
                    <option value="taeglich">{t("team.profil.taktTaeglich")}</option>
                    {["15m", "1h", "4h", "12h"].map((v) => (
                      <option key={v} value={v}>
                        {t("agent.heartbeat.schedule_interval", {
                          delta: fmtDelta((v.endsWith("m") ? 60_000 : 3_600_000) * parseInt(v, 10)),
                        })}
                      </option>
                    ))}
                  </select>
                  {rhythmus === "taeglich" && (
                    <input
                      type="time"
                      aria-label={t("team.profil.taktUhrzeit")}
                      value={wert}
                      onChange={(e) => setWert(e.target.value)}
                    />
                  )}
                </div>
                {rhythmus === "taeglich" && <p className="tm-prof-hinweis">{t("team.profil.taktServerzeit")}</p>}
                {knoepfe(!!titel.trim() && !!text.trim() && !!wert, taktSpeichern)}
              </>
            )}
          </Sektion>
        </>
      )}
      {speichern.isError && <p className="tm-fehler">{(speichern.error as Error).message}</p>}

      <Selbst agent={a} darf={darf} />

      <Sektion
        titel={t("team.profil.darf", { name })}
        aktion={
          !personal && (
            <Link className="tm-prof-link" to="/guardrails">
              {t("team.profil.leitplanken")}
            </Link>
          )
        }
      >
        <dl className="tm-prof-regeln">
          <div className="ok">
            <dt>{t("team.profil.darfAllein")}</dt>
            <dd>{t("team.profil.darfAlleinText")}</dd>
          </div>
          <div className="fragt">
            <dt>{t("team.profil.fragtVorher")}</dt>
            <dd>{fragt.length > 0 ? fragt.join(", ") : t("team.profil.fragtNichts")}</dd>
          </div>
          <div className="gesperrt">
            <dt>{t("team.profil.gesperrt")}</dt>
            <dd>{gesperrt.length > 0 ? gesperrt.join(", ") : t("team.profil.gesperrtNichts")}</dd>
          </div>
        </dl>
      </Sektion>

      {(cfg.data?.version ?? 0) > 0 && (
        <p className="tm-prof-hinweis stand">
          {t("team.profil.stand", { v: cfg.data!.version })}{" "}
          {level === "tech" && !roh && (
            <button className="tm-prof-link" onClick={() => setRoh(true)}>
              {t("team.profil.alsMarkdown")}
            </button>
          )}
        </p>
      )}
    </>
  );
}
