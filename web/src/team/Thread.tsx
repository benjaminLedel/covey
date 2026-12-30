import { useLooks } from "../look";
import { Fragment, lazy, Suspense, useEffect, useRef, useState, type CSSProperties } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link, useSearchParams } from "react-router";
import { PEOPLE_SLUG, api, chatMessageBody, inbox, isDraft, markThreadRead, photoUrl, post, setConversationMuted, type Agent, type ChatEntry, type ChatMark, type Department, type InboxEntry, type OrgChart, type Principal, type Verlauf } from "../api";
import { Markdown } from "../components/Markdown";
import { useSucheOeffnen } from "../components/Suche";
import { atLeast, canLogins, canManage, canRecord } from "../pages/agent/roles";
import Gesicht, { federfarbe } from "../components/Gesicht";
import { Avatar } from "../components/person";
import { NavIcon } from "../components/navicons";
import AnsEnde from "./AnsEnde";
import { useAmEnde } from "./amEnde";
import Kopf, { Zustand } from "./Kopf";
import Vorschlag from "./Vorschlag";
import Einstiege, { einstiege } from "./Einstiege";
import Antwortvorschlaege, { offeneFragen } from "./Antwortvorschlaege";
import Schritte, { useSchritte } from "./Schritte";
import { AnmeldungDialog } from "./Anmeldungen";
import { EintragTitel } from "../pages/Inbox";
import { AngabenDialog } from "./Angaben";
import { KontoDialog } from "./Konten";
import { NichtMehrMelden } from "./Hinweise";
import { atLevel, useChatLevel } from "../level";
import { RechnerZeile } from "./Rechner";
import { mitPanel, panelFrom, type PanelKey } from "./panelAddress";
import Attachments, { attachmentLimit } from "./Attachments";
import { ReportButton, ReportDialog, type ReportTarget } from "./Melden";
import { Refused } from "../components/Refused";

const AgentPanel = lazy(() => import("./AgentPanel"));
const EntryCard = lazy(() => import("../pages/Inbox").then((m) => ({ default: m.EntryCard })));

/* The direct conversation of the reader with one agent (#440), read through
 * the per-agent thread endpoint, which is an alias onto it.
 *
 * What stands in it is what the two said, and what a task opened here
 * reported back — its result, its error, its question. The rest of the
 * agent's backlog is not mirrored in; what is still running stands beside
 * the conversation, in the tasks tab of the panel, where the tasks button of
 * the head leads (#864).
 *
 * How much of the work shows is the reader's level: no steps on the simple
 * one, a line that unfolds on the standard one, every step with its command
 * on the technical one.
 *
 * One decision carries it from the first draft: **the answer stands at the
 * question, not at the input.** Every open question carries its own field,
 * and the field at the bottom always speaks to the agent. Two intentions,
 * two places. */

/* Wer spricht — und das entscheidet die HERKUNFT, nicht die Art des Eintrags.
   
   Vorher stand jede Aufgabe rechts, weil `message` als „von mir" galt. Ein
   Agent bekommt seine Arbeit aber auch aus einem Webhook, einem Takt oder von
   einem Kollegen; das alles stand damit auf der Seite des Lesers, der es nie
   geschrieben hatte — und ein Trainingslauf von vierzig Zeilen sah aus wie
   eine Nachricht, die man selbst getippt hat. */
const vonMir = (e: ChatEntry) =>
  e.author.startsWith("chat:") || e.author.startsWith("manual:") || e.author.startsWith("human:");

/* The person an origin names ("chat:a@b" → "a@b"). */
const person = (author: string) => author.slice(author.indexOf(":") + 1);

/* Ein AUFTRAG ist Arbeit, die von woanders kam: ein Webhook, ein Takt, ein
   Trainingslauf, ein Kollege. Er stand bis hierher auf der Seite des Agenten
   und sah damit aus, als hätte der Agent vierzig Zeilen Anweisung gesagt —
   dabei ist es das, was ihm gesagt wurde. Er bekommt deshalb keine Blase,
   sondern die Form einer Notiz am Rand: mittig, leise, mit der Quelle davor. */
const istAuftrag = (e: ChatEntry) => e.kind === "message" && !vonMir(e);

/** A message of one to a few emoji and nothing else, shown large (#396). */
const nurEmoji = (text: string) => /^(?:\p{Extended_Pictographic}|\p{Emoji_Modifier}|\p{Regional_Indicator}|\u200d|\uFE0F|\s){1,12}$/u.test(text.trim()) && /\p{Extended_Pictographic}|\p{Regional_Indicator}/u.test(text);

/** Woher die Arbeit kam, wenn nicht aus dem Chat: webhook:zammad → zammad. */
const herkunft = (author: string) => (author.startsWith("chat:") ? "" : author.split(":")[0]);

/* Ein Verlauf ohne Uhrzeiten ist eine Liste von Sätzen. Die Uhrzeit steht an
   jedem Eintrag, das Datum nur dort, wo es sich ändert — sonst liest man
   dreißigmal denselben Tag. */
const uhr = (iso: string, lang: string) =>
  new Date(iso).toLocaleTimeString(lang, { hour: "2-digit", minute: "2-digit" });
const tag = (iso: string) => new Date(iso).toDateString();

/* The panel beside the conversation is open on a wide window unless the
   person closed it; the choice is the browser's, like the panel's width. */
const PANEL_OFFEN = "covey.panel.open";
const WEIT = "(min-width: 1200px)";
function useWeit() {
  const [weit, setWeit] = useState(() => !!window.matchMedia?.(WEIT).matches);
  useEffect(() => {
    const mq = window.matchMedia?.(WEIT);
    if (!mq) return;
    const hoeren = () => setWeit(mq.matches);
    mq.addEventListener("change", hoeren);
    return () => mq.removeEventListener("change", hoeren);
  }, []);
  return weit;
}
const tagName = (iso: string, lang: string) => {
  const d = new Date(iso);
  const heute = new Date();
  const gestern = new Date(heute);
  gestern.setDate(heute.getDate() - 1);
  if (d.toDateString() === heute.toDateString()) return null; // „heute" steht nicht dran
  if (d.toDateString() === gestern.toDateString()) return "gestern";
  return d.toLocaleDateString(lang, { day: "numeric", month: "long", year: "numeric" });
};

export default function Thread({ agentId, me }: { agentId: string; me: Principal }) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const [text, setText] = useState("");
  const [antwortAuf, setAntwortAuf] = useState<string | null>(null);
  const [antwort, setAntwort] = useState("");
  const [anmeldung, setAnmeldung] = useState<string | null>(null);
  const [konto, setKonto] = useState<string | null>(null);
  const [angaben, setAngaben] = useState<{ task: string; wish: string } | null>(null);
  const level = useChatLevel();
  const sucheOeffnen = useSucheOeffnen();
  const [params, setParams] = useSearchParams();
  const [anhaenge, setAnhaenge] = useState<File[]>([]);
  const dateiwahl = useRef<HTMLInputElement>(null);
  const feld = useRef<HTMLTextAreaElement>(null);
  const verlaufRef = useRef<HTMLDivElement>(null);
  const inhaltRef = useRef<HTMLDivElement>(null);
  const { weg, ansEnde, loslassen } = useAmEnde(verlaufRef, inhaltRef);

  const agent = useQuery({
    queryKey: ["agent", agentId],
    queryFn: () => api<Agent>(`/agents/${agentId}`),
    /* While a start is under way the phase changes every few seconds and no
       event announces it — the runner reports bytes, not states. So the
       thread asks, and only then. */
    refetchInterval: (q) => (q.state.data?.phase || q.state.data?.wake_trouble ? 4_000 : false),
  });
  const thread = useQuery({
    queryKey: ["thread", agentId],
    queryFn: () => api<Verlauf>(`/agents/${agentId}/thread`),
    /* Der Push kommt über den Ereignisstrom (App.tsx, chat.go). Die halbe
       Minute daneben ist kein Takt mehr, sondern das Netz darunter: für die
       Verbindung, die abgerissen ist, ohne es zu melden. */
    refetchInterval: 30_000,
  });

  /* What waits for a person about this agent, and what was decided (#391):
     the inbox's entries, in the conversation they belong to. Open ones stand
     as cards above the input; decided ones as a line where they happened. */
  const offenBeiMir = useQuery({
    queryKey: ["inbox", "agent-offen", agentId],
    queryFn: () => inbox({ agent: agentId, status: "open", sort: "oldest", limit: 50 }),
    refetchInterval: 20_000,
  });
  const entschieden = useQuery({
    queryKey: ["inbox", "agent-entschieden", agentId],
    queryFn: () => inbox({ agent: agentId, status: "decided", sort: "newest", limit: 50 }),
    staleTime: 30_000,
  });
  /* controlling decides costs, nothing else (as in the inbox). An open
     question (#797) already stands in this conversation as the agent's
     question; it is not shown a second time as a card. */
  const sichtbar = (x: { type: string }) =>
    x.type !== "question" && (x.type === "approval" || me.Role !== "controlling");
  /* A proposal drafted in this conversation (#491) stands in it as a card;
     it is not shown a second time among the open points and decisions. */
  const imVerlauf = new Set((thread.data?.entries ?? []).flatMap((e) => (e.proposal ? [e.proposal.id] : [])));
  const nichtImVerlauf = (x: InboxEntry) => !imVerlauf.has(x.id);
  const offeneEntscheidungen = (offenBeiMir.data?.items ?? []).filter(sichtbar).filter(nichtImVerlauf);
  const protokoll = (entschieden.data?.items ?? [])
    .filter(sichtbar)
    .filter(nichtImVerlauf)
    .filter((d) => d.decided_at)
    .sort((a, b) => Date.parse(a.decided_at!) - Date.parse(b.decided_at!));

  /* What is on the screen has been read (#385), up to the newest entry
     shown. The sidebar's badge goes with it. */
  const neuestes = (thread.data?.entries ?? []).reduce((m, e) => (!m || Date.parse(e.at) > Date.parse(m) ? e.at : m), "");
  useEffect(() => {
    if (!neuestes) return;
    markThreadRead(agentId, neuestes)
      .then(() => qc.invalidateQueries({ queryKey: ["threads"] }))
      .catch(() => {});
  }, [agentId, neuestes, qc]);

  /* The head's quiet line (#440): role and department, not the slug; the
     department list is the one the shell keeps warm. */
  const abteilungen = useQuery({
    queryKey: ["departments"],
    queryFn: () => api<Department[] | null>("/departments"),
    staleTime: 300_000,
  });
  /* The reader's own photo stands at their messages; the org chart the shell
     keeps warm carries it. */
  const chart = useQuery({ queryKey: ["org-chart"], queryFn: () => api<OrgChart>("/org/chart"), staleTime: 300_000 });
  const ich = chart.data?.humans?.find((h) => h.id === me.ID);
  const meinFoto = ich ? photoUrl(ich.id, ich.photo_id) : undefined;
  const abteilung = (abteilungen.data ?? []).find((d) => d.id === agent.data?.department_id)?.name ?? "";
  const [gemeldet, setGemeldet] = useState<ReportTarget | null>(null);
  const stumm = useMutation({
    mutationFn: (muted: boolean) => setConversationMuted(thread.data!.conversation_id!, muted),
    onSettled: () => qc.invalidateQueries({ queryKey: ["thread", agentId] }),
  });

  const alle = thread.data?.entries ?? [];
  const entries = alle;
  const offen = offeneFragen(entries);
  const marken = thread.data?.marks ?? {};

  /* The panel with everything about the agent; its tab stands in the address.
     On a wide window it is open without one, until the person closes it. */
  const weit = useWeit();
  const [gemerkt, setGemerkt] = useState(() => localStorage.getItem(PANEL_OFFEN) !== "0");
  const panel: PanelKey | null = panelFrom(params.get("panel")) ?? (weit && gemerkt ? "profil" : null);
  const wer = useRef<HTMLButtonElement>(null);
  const zeigePanel = (ziel: PanelKey | null, sub?: string) => {
    if (weit) {
      localStorage.setItem(PANEL_OFFEN, ziel ? "1" : "0");
      setGemerkt(!!ziel);
    }
    setParams((prev) => {
      const n = mitPanel(prev, ziel);
      if (ziel && sub) n.set("sub", sub);
      return n;
    });
  };
  /* Where the agent runs, said in the head on the technical level. */
  const ort = useQuery({
    queryKey: ["placement", agentId],
    queryFn: () => api<{ runner_name?: string; live: boolean }>(`/agents/${agentId}/placement`),
    enabled: level === "tech" && !!agent.data && atLeast(agent.data.access, "view"),
    retry: false,
  });
  const vorgaenge = thread.data?.tasks ?? [];
  const aktuell = vorgaenge.find((v) => v.state === "in_progress");
  /* A stopped agent takes no messages (#414): nothing it is told would run,
     and the server refuses it too. The composer gives way to a sentence. */
  const gestoppt = !!agent.data?.killed;
  /* Who writes is the organisation's reach (#440), which the thread says;
     an older server that does not say it keeps the old rule. */
  const darfSchreiben = (thread.data?.can_write ?? canManage(me.Role)) && !gestoppt;
  /* The People colleague drafts new colleagues (#327): a message to her is a
     brief, and the thread says so before the first one — and again when
     somebody arrives through the "hire a colleague" door, whatever the
     history. Drafting is hers; hiring is a click on the draft's page. */
  const istPeople = agent.data?.slug === PEOPLE_SLUG;
  const leitfaden = istPeople && (params.get("einstellen") === "1" || alle.length === 0);
  /* „Denkt nach" hat zwei Quellen, und beide braucht es.
   
     Der Server weiß es: Eine angenommene Nachricht ohne Entscheidung steht
     als `pending` im Verlauf — das übersteht ein Neuladen und gilt auch für
     jemand anderen, der demselben Agenten zusieht.
   
     Der Browser weiß es früher: zwischen dem Klick auf Senden und der Antwort
     des Servers liegt noch ein Weg, und in dieser Zeit soll die Blase schon
     stehen. Eine Blase, die eine halbe Sekunde zu spät kommt, sieht aus wie
     eine Oberfläche, die nicht mitbekommen hat, dass man etwas getan hat.
   
     Dazu die alte Ableitung: Ein Lauf, der wirklich arbeitet, ist auch
     „tippen" — nur ist er es jetzt zusätzlich und nicht mehr ersatzweise. */
  const laeuft = alle.length > 0 && alle[alle.length - 1].task_state === "in_progress";
  const tippt = thread.data?.pending || laeuft;
  /* The steps of the work, by the reader's level (#864): none on the simple
     one. The first entry the agent wrote about a task carries them. */
  const mitSchritten = atLevel(level, "standard");
  const { schritte, gesperrt } = useSchritte(agentId, mitSchritten, laeuft);
  const ersteAntwort = new Set<number>();
  const mitAntwort = new Set<string>();
  alle.forEach((e, i) => {
    if (!e.task_id || e.kind === "message" || mitAntwort.has(e.task_id)) return;
    mitAntwort.add(e.task_id);
    ersteAntwort.add(i);
  });
  const laufendeAufgabe = laeuft ? alle[alle.length - 1].task_id : undefined;
  /* Between "sent" and "working" lies the start: a cold one takes a minute,
     the first on a host fetches an image and takes longer. Silence there
     reads as "nothing happened". So the thread says "on it" as soon as the
     message is a task, names the phase the runner reports while the
     workplace is prepared, and says why when the wake fails — the platform
     speaking about itself, in a status line and not in the agent's voice. */
  const letzte = alle.length > 0 ? alle[alle.length - 1] : null;
  const angenommen = !!letzte && letzte.kind === "message" && !!letzte.task_id && letzte.task_state === "open";
  const phase = agent.data?.phase;
  const sorge = agent.data?.wake_trouble;
  const startet = !tippt && (angenommen || !!phase);
  const phaseText = (() => {
    if (!phase) return t("team.startetAllgemein");
    if (phase.phase === "image") {
      const mb = phase.bytes ? ` (${Math.round(phase.bytes / 1_048_576)} MB)` : "";
      return t("team.startetImage", { mb });
    }
    if (phase.phase === "home") return t("team.startetHome");
    return t("team.startetAllgemein");
  })();

  /* A file attached here travels with the message (#586): the server keeps
     it at the message and puts it into the agent's home under `chat/`, and
     what the agent reads of the message names the path. The Files tab's
     upload was the way before; it needs the manage role, which a person who
     may only chat does not have. */
  /* Text and files travel as the mutation's variables (#647): onMutate
     clears the composer, and a mutationFn that read the files from the
     component state sent whatever the next render held — nothing. */
  const neu = useMutation({
    mutationFn: async ({ nachricht, dateien }: { nachricht: string; dateien: File[] }) =>
      api(`/agents/${agentId}/messages`, { method: "POST", body: chatMessageBody(nachricht, dateien) }),
    /* Die eigene Nachricht steht im Verlauf, bevor der Server sie bestätigt
       hat. Das ist keine Beschönigung: Sie IST abgeschickt, und ob ein Chat
       sich anfühlt wie ein Chat, entscheidet sich genau hier — an dem
       Augenblick zwischen dem Tippen und dem Sehen.
   
       Scheitert das Abschicken, wird der vorherige Stand zurückgelegt und der
       Text steht wieder im Feld: nichts verschwindet stillschweigend. */
    onMutate: async ({ nachricht, dateien }: { nachricht: string; dateien: File[] }) => {
      await qc.cancelQueries({ queryKey: ["thread", agentId] });
      const vorher = qc.getQueryData<Verlauf>(["thread", agentId]);
      qc.setQueryData<Verlauf>(["thread", agentId], (alt) => ({
        entries: [
          ...(alt?.entries ?? []),
          {
            kind: "message",
            id: `unterwegs-${Date.now()}`,
            task_title: "",
            task_state: "",
            author: `chat:${me.Email}`,
            text: nachricht,
            at: new Date().toISOString(),
            unterwegs: true,
            attachments: dateien.map((f, i) => ({ id: `unterwegs-${i}`, name: f.name, mime: "", size: f.size })),
          } as ChatEntry,
        ],
        marks: alt?.marks ?? {},
        pending: true,
      }));
      setText("");
      setAnhaenge([]);
      ansEnde();
      return { vorher, nachricht, dateien };
    },
    onError: (_fehler, _nachricht, ctx) => {
      if (ctx?.vorher) qc.setQueryData(["thread", agentId], ctx.vorher);
      if (ctx?.nachricht) setText(ctx.nachricht);
      if (ctx?.dateien) setAnhaenge(ctx.dateien);
    },
    /* In jedem Fall neu holen: Die eingefügte Zeile ist eine Behauptung, der
       Verlauf vom Server ist die Wahrheit. */
    onSettled: () => qc.invalidateQueries({ queryKey: ["thread", agentId] }),
  });

  const beantworten = useMutation({
    mutationFn: ({ taskId, text }: { taskId: string; text: string }) =>
      post<{ woken: boolean }>(`/tasks/${taskId}/reply`, { text }),
    onSuccess: () => {
      setAntwortAuf(null);
      setAntwort("");
      qc.invalidateQueries({ queryKey: ["thread", agentId] });
      qc.invalidateQueries({ queryKey: ["inbox"] });
    },
  });

  const [blitz, setBlitz] = useState<string | null>(null);
  /* Hinspringen: an den Vorgang, nicht an die Zeile. Die Zeilen eines
     Vorgangs gehören zusammen, und wer eine Notiz sucht, will sehen, wozu sie
     gehört.
   
     Was nicht im Fenster liegt, gibt es hier nicht: Die Suche reicht über
     zweihundert Vorgänge, der Verlauf zeigt zwanzig. Dann führt der Sprung zu
     allen Aufgaben in der Seitenleiste, wo auch der älteste Vorgang noch
     steht — eine Sackgasse wäre die einzige Antwort, die nicht in Frage
     kommt. */
  const stelle = (gruppe: string) => document.querySelector(`[data-gruppe="${CSS.escape(gruppe)}"]`);
  const hinspringen = (gruppe: string) => {
    const el = stelle(gruppe);
    if (!el) {
      zeigePanel("aufgaben", "alle");
      return;
    }
    loslassen();
    el.scrollIntoView({ block: "center", behavior: "smooth" });
    setBlitz(gruppe);
    setTimeout(() => setBlitz(null), 2400);
  };

  /* ?zu= kommt aus der Suche. Einmal ausgeführt, verschwindet es aus der
     Adresse: Ein Neuladen soll nicht wieder springen, und die Adresse eines
     Gesprächs ist das Gespräch, nicht die Stelle, über die man hineinkam. */
  useEffect(() => {
    const zu = params.get("zu");
    if (!zu || thread.isLoading) return;
    hinspringen(zu);
    const rest = new URLSearchParams(params);
    rest.delete("zu");
    setParams(rest, { replace: true });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [params, thread.isLoading]);

  /* Reagieren. Die Antwort interessiert nicht — der Verlauf wird ohnehin neu
     geholt, und er ist die Wahrheit. */
  const reagieren = useMutation({
    mutationFn: ({ taskId, emoji }: { taskId: string; emoji: string }) =>
      post(`/tasks/${taskId}/reactions`, { emoji }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["thread", agentId] }),
  });

  /* The server's limits, said before the upload rather than after it. */
  const grenze = attachmentLimit(t, anhaenge);
  const abschicken = () => {
    const n = text.trim();
    if ((n || anhaenge.length > 0) && !grenze && !neu.isPending) neu.mutate({ nachricht: n, dateien: anhaenge });
  };

  const zustand = agent.data?.killed
    ? "killed"
    : offeneEntscheidungen.length > 0
      ? "waiting"
      : agent.data?.status === "sleeping"
        ? "sleeping"
        : "working";

  useLooks();
  const schliessePanel = () => {
    zeigePanel(null);
    /* The conversation is hidden under the panel on a narrow window until the
       next paint, so the focus returns after it. */
    requestAnimationFrame(() => wer.current?.focus());
  };

  return (
    <div className={`tm-mit-panel${panel ? " offen" : ""}`}>
      <div
        className="tm-thread"
        style={agent.data ? ({ "--feder": federfarbe(agent.data.slug) } as CSSProperties) : undefined}
      >
        <Kopf
          verlauf={verlaufRef}
          zeichen={
            agent.data ? (
              <Gesicht schluessel={agent.data.slug} zustand={zustand} groesse={46} />
            ) : null
          }
          titel={
            agent.data ? (
              /* The face and the name open the panel; the button reaches over both. */
              <button
                ref={wer}
                className="tm-kopf-oeffnen"
                aria-expanded={!!panel}
                title={t(panel ? "team.panel.schliessen" : "team.panel.oeffnen")}
                onClick={() => zeigePanel(panel ? null : "profil")}
              >
                {agent.data.display_name}
              </button>
            ) : (
              "…"
            )
          }
          zeile={
            agent.data && (
              <>
                {/* A job title that is the department's name is said once (#640). */}
                {(agent.data.job_title || abteilung) && (
                  <span>{[...new Set([agent.data.job_title, abteilung].filter(Boolean))].join(", ")}</span>
                )}
                <Zustand
                  zustand={agent.data.killed ? "killed" : agent.data.status === "sleeping" ? "sleeping" : "working"}
                  text={
                    agent.data.killed
                      ? t("conversation.stopped")
                      : agent.data.status === "sleeping"
                        ? t("conversation.asleep")
                        : aktuell
                          ? t("conversation.workingOn", {
                              title: aktuell.redacted ? t("agent.backlog.redactedTitle") : aktuell.title,
                            })
                          : t("conversation.working")
                  }
                />
                {level === "tech" && ort.data?.runner_name && (
                  <span>{t("conversation.runsOn", { where: ort.data.runner_name })}</span>
                )}
              </>
            )
          }
          aktionen={[
            /* The tasks are a tab of the panel, not a button of their own (#939). */
            { icon: "search", label: t("team.imVerlaufSuchen"), onClick: () => agent.data && sucheOeffnen(agent.data) },
            {
              icon: "panel",
              label: t(panel ? "team.panel.schliessen" : "team.panel.zeigen"),
              an: !!panel,
              /* On a narrow window the face and the name open the panel. */
              nurBreit: true,
              onClick: () => (panel ? schliessePanel() : zeigePanel("profil")),
            },
          ]}
          menue={[
            { icon: "user", label: t("conversation.profile"), onClick: () => zeigePanel("profil") },
            ...(thread.data?.conversation_id
              ? [
                  {
                    icon: "bell",
                    label: thread.data.muted ? t("conversation.unmute") : t("conversation.mute"),
                    an: !!thread.data.muted,
                    onClick: () => stumm.mutate(!thread.data?.muted),
                  },
                ]
              : []),
          ]}
        />

        <Refused of={stumm} className="tm-fehler" />
        {gemeldet && <ReportDialog target={gemeldet} me={me} onClose={() => setGemeldet(null)} />}

        {agent.data && !istPeople && atLeast(agent.data.access, "view") && (
          <RechnerZeile agentId={agent.data.id} name={agent.data.display_name} />
        )}
        <div className="tm-verlauf" ref={verlaufRef}>
          <div className="tm-verlauf-inhalt" ref={inhaltRef}>
          {thread.isLoading && <p className="tm-leise">{t("common.loading")}</p>}
          {!thread.isLoading && leitfaden && (
            <div className="tm-leitfaden" role="note">
              <p className="tm-leitfaden-titel">{t("team.einstellenLeerTitel", { name: agent.data?.display_name ?? "" })}</p>
              <p className="tm-leise">{t("team.einstellenLeerText", { name: agent.data?.display_name ?? "" })}</p>
              {/* She may be a draft herself: then nothing she is told runs
                  until somebody hires her — say so where the brief is typed,
                  not after it was sent. */}
              {agent.data && isDraft(agent.data) && (
                <p className="tm-leitfaden-warnung">
                  {t("brief.waitingForHire", { name: agent.data.display_name })}{" "}
                  <Link to={`/agents/${agent.data.id}`}>{t("team.entwurfPruefen")}</Link>
                </p>
              )}
            </div>
          )}
          {!thread.isLoading && entries.length === 0 && !istPeople && (
            <div className="tm-leer">
              <p>{t("team.leerTitel", { name: agent.data?.display_name ?? "" })}</p>
              <p className="tm-leise">{t("team.leerText")}</p>
            </div>
          )}

          {entries.map((e, i) => {
            /* Die Nachricht und die Aufgabe, die aus ihr wurde, gehören
               zusammen — sonst zählt dieselbe Bitte als zwei Gruppen und der
               Trenner fällt zwischen sie. */
            const gruppe = (x: ChatEntry) => x.task_id ?? x.id;
            const neuerVorgang = i === 0 || gruppe(entries[i - 1]) !== gruppe(e);
            /* A run (#396): the same speaker again within five minutes, on
               the same day, in plain conversation. Only its first entry carries
               the face and the head; a question, a result or an error always
               starts one of its own. */
            const vorige = i > 0 ? entries[i - 1] : null;
            const schlicht = (x: ChatEntry) => x.kind === "message" || x.kind === "answer" || x.kind === "note";
            const folgt =
              !!vorige &&
              !istAuftrag(e) &&
              !istAuftrag(vorige) &&
              schlicht(e) &&
              schlicht(vorige) &&
              vorige.author === e.author &&
              tag(vorige.at) === tag(e.at) &&
              Date.parse(e.at) - Date.parse(vorige.at) < 5 * 60_000 &&
              !(neuerVorgang && e.task_id && e.kind !== "message");
            const neuerTag = i === 0 || tag(entries[i - 1].at) !== tag(e.at);
            const datum = neuerTag ? tagName(e.at, i18n.language) : null;
            const quelle = e.kind === "message" ? herkunft(e.author) : "";
            const davor = protokoll.filter(
              (d) => (i === 0 || Date.parse(d.decided_at!) > Date.parse(entries[i - 1].at)) && Date.parse(d.decided_at!) <= Date.parse(e.at),
            );
            return (
              <Fragment key={`${e.task_id}-${e.kind}-${i}`}>
                {davor.map((d) => (
                  <Entschieden key={`${d.type}:${d.id}`} entry={d} />
                ))}
                {datum && <div className="tm-tag">{datum === "gestern" ? t("team.gestern") : datum}</div>}
                {/* Der Anker: die Stelle, an die ein Treffer der Suche und ein
                    Klick in der Vorgangsleiste springen. Er ist unsichtbar, bis
                    er getroffen wird — dann blitzt er einmal auf, damit man
                    sieht, wo man gelandet ist, statt es zu suchen. */}
                {neuerVorgang && (
                  <span
                    className={`tm-anker${blitz === gruppe(e) ? " blitzt" : ""}`}
                    data-gruppe={gruppe(e)}
                    aria-hidden="true"
                  />
                )}
                {/* Der Trenner führt einen Vorgang ein, dessen Kopf man sonst
                    nicht sähe. Eine Nachricht ist ihr eigener Kopf, ein Auftrag
                    auch — dort wiederholte die Linie nur, was direkt darunter
                    steht. Und eine beantwortete Nachricht hat gar keinen
                    Vorgang; eine Linie darüber wäre die Behauptung, es sei
                    Arbeit gewesen. */}
                {neuerVorgang && e.task_id && e.kind !== "message" && (
                  <div className="tm-vorgang">
                    <span className="tm-vorgang-linie" aria-hidden="true" />
                    <button className="tm-vorgang-titel" onClick={() => zeigePanel("aufgaben")}>
                      {e.task_title}
                    </button>
                    <span className="tm-vorgang-linie" aria-hidden="true" />
                  </div>
                )}

                {mitSchritten && !gesperrt && ersteAntwort.has(i) && (
                  <Schritte
                    agentId={agentId}
                    taskId={e.task_id!}
                    bekannt={schritte(e.task_id!)}
                    laeuft={e.task_state === "in_progress"}
                  />
                )}
                {istAuftrag(e) ? (
                  <details className="tm-auftrag">
                    <summary>
                      {/* Where the work came from is a technical label: the
                          plain word on the simple level, the source on the
                          standard one, the whole origin on the technical. */}
                      <span className={`tm-auftrag-quelle${level === "tech" ? " mono" : ""}`}>
                        {level === "simple" ? t("team.auftrag") : level === "tech" ? e.author : quelle || t("team.auftrag")}
                      </span>
                      <span className="tm-auftrag-titel">{e.task_title}</span>
                      <time dateTime={e.at}>{uhr(e.at, i18n.language)}</time>
                    </summary>
                    <div className="tm-auftrag-text">
                      <Markdown text={e.text} />
                    </div>
                  </details>
                ) : (
                <article
                  className={`tm-blase ${vonMir(e) ? "ich" : "er"} k-${e.kind}${e.unterwegs ? " unterwegs" : ""}${folgt ? " folgt" : ""}${nurEmoji(e.text) ? " emoji" : ""}`}
                  title={folgt ? uhr(e.at, i18n.language) : undefined}
                >
                  {/* Everybody speaks from the left, under their face and name —
                      the face only at the first entry of a run. */}
                  <span className="tm-blase-wer" aria-hidden="true">
                    {folgt ? null : vonMir(e) ? (
                      <Avatar
                        name={person(e.author) === me.Email ? me.DisplayName || me.Email : person(e.author)}
                        human
                        size={36}
                        photo={person(e.author) === me.Email ? meinFoto : undefined}
                      />
                    ) : (
                      <Gesicht schluessel={agent.data?.slug ?? "?"} groesse={36} />
                    )}
                  </span>
                  <div className="tm-blase-inhalt">
                  {/* The head names who speaks (#396) and, only where it means
                      something, the kind of entry. */}
                  {!folgt && (
                    <div className="tm-blase-kopf">
                      {vonMir(e) ? (
                        <span className="tm-blase-name">
                          {person(e.author) === me.Email ? me.DisplayName || me.Email : person(e.author)}
                        </span>
                      ) : (
                        <>
                          <span className="tm-blase-name">{agent.data?.display_name ?? ""}</span>
                          {/* A told result reads as what it is, a message; the
                              mark stays for questions and errors (#411). */}
                          {(e.kind === "question" || (e.kind === "result" && !e.said) || e.kind === "error") && (
                            <span className={`tm-blase-art a-${e.kind}`}>{t(`chat.kind.${e.kind}`)}</span>
                          )}
                        </>
                      )}
                      <time dateTime={e.at}>{uhr(e.at, i18n.language)}</time>
                    </div>
                  )}
                  {e.kind === "config_proposal" && e.proposal ? (
                    <Vorschlag card={e.proposal} />
                  ) : e.said || e.text ? (
                    <div className="tm-blase-text">
                      <Markdown text={e.said || e.text} />
                    </div>
                  ) : null}
                  <Attachments files={e.attachments} />
                  {/* What the agent said is told from the report; the report
                      itself stays one click away, so nobody has to take the
                      sentence on trust (#411). */}
                  {e.said && (
                    <details className="tm-bericht">
                      <summary>{t("chat.bericht")}</summary>
                      <div className="tm-blase-text">
                        <Markdown text={e.text} />
                      </div>
                    </details>
                  )}

                  {/* The drafts a hiring task produced: the colleague as a card,
                      and the way to the page where hiring is (#327). Read off
                      the recording, not off her report. */}
                  {(e.kind === "result" || e.kind === "question") && e.drafts && e.drafts.length > 0 && (
                    <ul className="tm-entwuerfe">
                      {e.drafts.map((d) => (
                        <li key={d.id} className={`tm-entwurf${d.hired_at ? " eingestellt" : ""}`}>
                          <span className="tm-entwurf-zeichen" aria-hidden="true">
                            <Gesicht schluessel={d.slug} zustand={d.hired_at ? "working" : "sleeping"} groesse={26} />
                          </span>
                          <span className="tm-entwurf-text">
                            <span className="tm-entwurf-name">{d.display_name}</span>
                            <span className="tm-entwurf-rolle">{d.job_title || (level === "simple" ? "" : d.slug)}</span>
                          </span>
                          {d.hired_at ? (
                            <Link to={`/team/${d.id}`} className="tm-entwurf-hin">
                              {t("team.eingestellt")}
                            </Link>
                          ) : (
                            <Link to={`/agents/${d.id}`} className="tm-entwurf-hin">
                              {t("team.entwurfPruefen")}
                            </Link>
                          )}
                        </li>
                      ))}
                    </ul>
                  )}

                  {!!e.notices?.length && darfSchreiben && <NichtMehrMelden agentId={agentId} name={agent.data?.display_name ?? ""} liste={e.notices} />}

                  {/* Die offene Frage trägt ihre Antwort selbst. */}
                  {["answer", "result", "error"].includes(e.kind) && i === entries.length - 1 && darfSchreiben && (
                    <Antwortvorschlaege
                      liste={e.suggestions}
                      gesperrt={neu.isPending}
                      onWahl={(s) => neu.mutate({ nachricht: s, dateien: [] })}
                    />
                  )}
                  {offen.has(e) && darfSchreiben && e.task_id && (
                    <div className="tm-antwort">
                      <Antwortvorschlaege
                        liste={e.suggestions}
                        gesperrt={beantworten.isPending}
                        onWahl={(s) => beantworten.mutate({ taskId: e.task_id!, text: s })}
                      />
                      {antwortAuf === e.task_id ? (
                        <>
                          <textarea
                            autoFocus
                            rows={2}
                            value={antwort}
                            onChange={(ev) => setAntwort(ev.target.value)}
                            onKeyDown={(ev) => {
                              if (ev.key === "Enter" && !ev.shiftKey) {
                                ev.preventDefault();
                                if (antwort.trim()) beantworten.mutate({ taskId: e.task_id!, text: antwort.trim() });
                              }
                              if (ev.key === "Escape") setAntwortAuf(null);
                            }}
                            aria-label={t("chat.placeholderAnswer")}
                            placeholder={t("chat.placeholderAnswer")}
                          />
                          <div className="tm-antwort-knoepfe">
                            <button
                              className="btn primary sm"
                              disabled={!antwort.trim() || beantworten.isPending}
                              onClick={() => beantworten.mutate({ taskId: e.task_id!, text: antwort.trim() })}
                            >
                              {t("chat.answer")}
                            </button>
                            <button className="btn sm" onClick={() => setAntwortAuf(null)}>
                              {t("team.abbrechen")}
                            </button>
                          </div>
                        </>
                      ) : (
                        <div className="tm-antwort-knoepfe">
                          {/* A step only a person can do, in the agent's browser (#959). */}
                          {e.browser && canRecord(me.Role, agent.data?.access) && (
                            <button className="btn primary sm" onClick={() => zeigePanel("browser")}>
                              {t("chat.toBrowser")}
                            </button>
                          )}
                          {/* A login the agent asks for: into a form, never into the chat (#961). */}
                          {e.login && canLogins(me.Role, agent.data?.access) && (
                            <button className="btn primary sm" onClick={() => setAnmeldung(e.login!)}>
                              {t("logins.enter")}
                            </button>
                          )}
                          {/* The person's own details: theirs to give, nobody else's (#962). */}
                          {e.details && e.task_id && e.details_for === me.ID && (
                            <button className="btn primary sm" onClick={() => setAngaben({ task: e.task_id!, wish: e.details! })}>
                              {t("details.enter")}
                            </button>
                          )}
                          {/* An account of this person: they sign in, nobody else can (#985). */}
                          {e.connect && e.connect_for === me.ID && (
                            <button className="btn primary sm" onClick={() => setKonto(e.connect!)}>
                              {t("connect.button")}
                            </button>
                          )}
                          <button className="btn sm" onClick={() => setAntwortAuf(e.task_id!)}>
                            {t("chat.answer")}
                          </button>
                        </div>
                      )}
                    </div>
                  )}
                  {/* Die Reaktionen hängen an der AUFGABE und stehen deshalb
                      nur am Kopf ihrer Gruppe — an jedem Eintrag gezeigt,
                      stünde dasselbe Zeichen drei-, viermal untereinander und
                      sähe aus wie vier Reaktionen. */}
                  {neuerVorgang && e.task_id && marken[e.task_id] && (
                    <>
                      <Marken
                        marken={marken[e.task_id]}
                        darf={darfSchreiben}
                        aufKlick={(emoji) => reagieren.mutate({ taskId: e.task_id!, emoji })}
                      />
                      <Refused of={reagieren} at={(v) => v.taskId === e.task_id} />
                    </>
                  )}
                  </div>
                  {!vonMir(e) && e.message_id && thread.data?.conversation_id && (
                    <ReportButton
                      onClick={() =>
                        setGemeldet({
                          conversation: thread.data!.conversation_id!,
                          message: e.message_id!,
                          name: agent.data?.display_name ?? "",
                          human: false,
                        })
                      }
                    />
                  )}
                </article>
                )}
              </Fragment>
            );
          })}
          {protokoll
            .filter((d) => entries.length === 0 || Date.parse(d.decided_at!) > Date.parse(entries[entries.length - 1].at))
            .map((d) => (
              <Entschieden key={`${d.type}:${d.id}`} entry={d} />
            ))}
          {/* What waits for this person's decision, with its buttons (#391). */}
          {offeneEntscheidungen.length > 0 && (
            <section className="tm-entscheiden" data-tour="entscheiden" aria-label={t("team.wartet")}>
              <h3 className="sr-only">{t("team.wartet")}</h3>
              <Suspense fallback={null}>
                {offeneEntscheidungen.map((d) => (
                  <div key={`${d.type}:${d.id}`} className="tm-entscheiden-karte">
                    <EntryCard entry={d} me={me} imGespraech />
                  </div>
                ))}
              </Suspense>
            </section>
          )}
          {/* Der Agent arbeitet gerade an dem, was zuletzt im Verlauf steht —
              das sagt die Aufgabe selbst, es ist keine Vermutung. Drei Punkte
              sind dafür die Form, die jeder schon kennt. */}
          {!tippt && angenommen && sorge && (
            <p className="tm-status warn" role="status">
              {t("team.kannNichtStarten", { error: sorge.error ?? "" })}
            </p>
          )}
          {startet && !sorge && (
            <p className="tm-status" role="status">
              <span className="tm-status-punkt" aria-hidden="true" />
              <strong>{t("team.binDran")}</strong> {phaseText}
            </p>
          )}
          {tippt && (
            <article className="tm-blase er tm-tippt">
              <span className="tm-blase-wer" aria-hidden="true">
                <Gesicht schluessel={agent.data?.slug ?? "?"} zustand="thinking" groesse={36} />
              </span>
              <div className="tm-blase-inhalt">
                <div className="tm-tippt-blase" aria-label={t("team.arbeitetGerade")}>
                  <span /> <span /> <span />
                  {/* Without the steps, the word says that work is going on. */}
                  {!mitSchritten && laeuft && <em>{t("chat.working")}</em>}
                </div>
                {mitSchritten && !gesperrt && laufendeAufgabe && !mitAntwort.has(laufendeAufgabe) && (
                  <Schritte agentId={agentId} taskId={laufendeAufgabe} bekannt={schritte(laufendeAufgabe)} laeuft />
                )}
              </div>
            </article>
          )}
          </div>
          <AnsEnde zeigen={weg} onClick={ansEnde} />
        </div>

        {/* Das Feld unten richtet sich immer an den Agenten — nie an eine
            wartende Frage; die beantwortet man an ihr selbst. */}
        {gestoppt && (
          <p className="tm-gestoppt" role="note">
            {t("team.gestopptHinweis", { name: agent.data?.display_name ?? "" })}
          </p>
        )}
        <div className="tm-eingabe" data-tour="eingabe" hidden={gestoppt}>
          {anhaenge.length > 0 && (
            <div className="tm-anhaenge">
              {anhaenge.map((f, i) => (
                <span key={`${f.name}-${i}`} className="tm-anhang">
                  <NavIcon name="clip" />
                  <span className="tm-anhang-name">{f.name}</span>
                  <button
                    onClick={() => setAnhaenge((a) => a.filter((_, j) => j !== i))}
                    aria-label={t("team.anhangEntfernen", { name: f.name })}
                    title={t("team.anhangEntfernen", { name: f.name })}
                  >
                    ×
                  </button>
                </span>
              ))}
            </div>
          )}
          {/* What fits the moment, sent with one click (#928); gone while
              something of one's own is being written. */}
          {darfSchreiben && !istPeople && thread.data && !text.trim() && anhaenge.length === 0 && antwortAuf === null && (
            <Einstiege
              liste={einstiege({
                leer: entries.length === 0,
                laeuft: laeuft || startet,
                eigene: offen.size > 0 || offeneEntscheidungen.length > 0 || (entries[entries.length - 1]?.suggestions?.length ?? 0) > 0,
              })}
              gesperrt={neu.isPending}
              onWahl={(s) => neu.mutate({ nachricht: s, dateien: [] })}
            />
          )}
          <div className="tm-eingabe-reihe">
            <input
              ref={dateiwahl}
              type="file"
              multiple
              hidden
              onChange={(ev) => {
                // Taken off the input before it is cleared (#652): the updater
                // may run after that, and would add an empty list.
                const gewaehlt = Array.from(ev.target.files ?? []);
                setAnhaenge((a) => [...a, ...gewaehlt]);
                ev.target.value = "";
              }}
            />
            <button
              className="tm-eingabe-knopf"
              onClick={() => dateiwahl.current?.click()}
              disabled={!darfSchreiben}
              title={t("team.anhaengen")}
              aria-label={t("team.anhaengen")}
            >
              <NavIcon name="plus" />
            </button>
            <textarea
              ref={feld}
              rows={1}
              value={text}
              onChange={(ev) => setText(ev.target.value)}
              onKeyDown={(ev) => {
                if (ev.key === "Enter" && !ev.shiftKey) {
                  ev.preventDefault();
                  abschicken();
                }
              }}
              disabled={!darfSchreiben}
              placeholder={
                !darfSchreiben
                  ? t("chat.readOnly")
                  : istPeople
                    ? t("brief.placeholder")
                    : agent.data?.display_name
                      ? t("chat.placeholderTo", { name: agent.data.display_name })
                      : t("chat.placeholder")
              }
              aria-label={t("chat.placeholder")}
            />
            <button
              className="tm-eingabe-senden"
              onClick={abschicken}
              disabled={!darfSchreiben || (!text.trim() && anhaenge.length === 0) || !!grenze || neu.isPending}
              title={t("chat.send")}
              aria-label={t("chat.send")}
            >
              <NavIcon name="arrowUp" />
            </button>
          </div>
        </div>
        {grenze && <p className="tm-fehler">{grenze}</p>}
        {(neu.isError || beantworten.isError) && (
          <p className="tm-fehler">{String(neu.error ?? beantworten.error)}</p>
        )}
      </div>
      {konto && <KontoDialog provider={konto} agent={{ id: agentId, name: agent.data?.display_name ?? "" }} onClose={() => setKonto(null)} />}
      {angaben && (
        <AngabenDialog agentId={agentId} name={agent.data?.display_name ?? ""} taskId={angaben.task} wish={angaben.wish} onClose={() => setAngaben(null)} />
      )}
      {anmeldung && (
        <AnmeldungDialog agentId={agentId} name={agent.data?.display_name ?? ""} site={anmeldung} onClose={() => setAnmeldung(null)} />
      )}
      {panel && agent.data && (
        <Suspense fallback={null}>
          <AgentPanel
            key={agentId}
            agent={agent.data}
            me={me}
            panel={panel}
            zustand={zustand}
            aufgabe={aktuell ? (aktuell.redacted ? t("agent.backlog.redactedTitle") : aktuell.title) : undefined}
            onClose={schliessePanel}
            onJump={(id) => {
              /* On a narrow window the panel covers the conversation. */
              if (stelle(id) && !weit) zeigePanel(null);
              requestAnimationFrame(() => hinspringen(id));
            }}
          />
        </Suspense>
      )}
    </div>
  );
}

/* Die Reaktionen eines Vorgangs — und der eine Knopf, der eine hinzufügt.
 *
 * Sechs Zeichen, nicht die ganze Tastatur: Eine Auswahl, die alles anbietet,
 * verlangt eine Entscheidung; sechs verlangen einen Klick. Die sechs sind
 * die, die in einem Arbeitsverlauf etwas bedeuten — gesehen, verstanden,
 * gut, dringend, unklar, danke — und nicht die, die am häufigsten benutzt
 * werden.
 */
const ZEICHEN = ["\u{1F440}", "\u{1F44D}", "\u{1F389}", "\u{1F525}", "\u{1F914}", "\u{1F64F}"];

function Marken({
  marken,
  darf,
  aufKlick,
}: {
  marken: ChatMark[];
  darf: boolean;
  aufKlick: (emoji: string) => void;
}) {
  const { t } = useTranslation();
  const [offen, setOffen] = useState(false);
  if (marken.length === 0 && !darf) return null;
  return (
    <div className="tm-marken">
      {marken.map((m) => (
        <button
          key={m.emoji}
          className={`tm-marke ${m.mine ? "meine" : ""}`}
          onClick={() => darf && aufKlick(m.emoji)}
          disabled={!darf}
          title={m.who.map((w) => w.split(":").slice(1).join(":") || w).join(", ")}
        >
          <span aria-hidden="true">{m.emoji}</span>
          {m.count > 1 && <span className="tm-marke-zahl">{m.count}</span>}
        </button>
      ))}
      {darf && (
        <div className="tm-marke-wahl">
          <button
            className="tm-marke tm-marke-plus"
            onClick={() => setOffen((v) => !v)}
            aria-expanded={offen}
            aria-label={t("team.reagieren")}
            title={t("team.reagieren")}
          >
            +
          </button>
          {offen && (
            <>
              <div className="tm-marke-hinter" onClick={() => setOffen(false)} />
              <div className="tm-marke-liste" role="menu">
                {ZEICHEN.map((z) => (
                  <button
                    key={z}
                    role="menuitem"
                    onClick={() => {
                      setOffen(false);
                      aufKlick(z);
                    }}
                  >
                    {z}
                  </button>
                ))}
              </div>
            </>
          )}
        </div>
      )}
    </div>
  );
}

/* A decided entry as one line of the conversation (#391): what it was,
   how it ended, when. The conversation is the record. */
function Entschieden({ entry }: { entry: InboxEntry }) {
  const { t, i18n } = useTranslation();
  return (
    <div className={`tm-entschieden st-${entry.status}`}>
      <span className="tm-entschieden-art">{t(`inbox.type.${entry.type}`)}</span>
      <span className="tm-entschieden-titel"><EintragTitel entry={entry} /></span>
      <span className="tm-entschieden-wie">{t(`inbox.status.${entry.status}`, entry.status)}</span>
      <time dateTime={entry.decided_at}>{uhr(entry.decided_at!, i18n.language)}</time>
    </div>
  );
}
