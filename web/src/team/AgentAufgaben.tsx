import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, post, type Agent, type Laufend, type Principal, type Task } from "../api";
import Dauer from "../components/Dauer";
import { NavIcon } from "../components/navicons";
import { atLevel, useLevel } from "../level";
import { Backlog } from "../pages/agent/Backlog";
import { canManage, canWork } from "../pages/agent/roles";
import Regelmaessig from "./Regelmaessig";

/* The agent's tasks, beside the conversation (#864): what runs, what is open,
 * what is done — and the field that gives it a new one. This is where the
 * head's task button leads; nothing about tasks stands above the messages.
 *
 * The list is the short form. The board with its columns, the search and the
 * archive are the same tab's second view, behind "all tasks". */

const FERTIG = ["done", "failed", "cancelled"];
const KURZ = 5;

/** Put off, and the moment has not come (#956). */
const istSpaeter = (x: Task) => x.state === "open" && !!x.not_before && Date.parse(x.not_before) > Date.now();

/** What <input type="datetime-local"> takes: local time without an offset. */
const lokal = (d: Date) => new Date(d.getTime() - d.getTimezoneOffset() * 60_000).toISOString().slice(0, 16);

export default function AgentAufgaben({
  agent: a,
  me,
  alle,
  zeigeAlle,
  onJump,
  onShowRecording,
}: {
  agent: Agent;
  me: Principal;
  /** The board instead of the list (?sub=alle). */
  alle: boolean;
  zeigeAlle: (an: boolean) => void;
  /** To the place in the conversation where the task stands. */
  onJump?: (taskId: string) => void;
  onShowRecording: (taskId: string, title: string) => void;
}) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const level = useLevel();
  const darf = canWork(me.Role, a.access);
  const [titel, setTitel] = useState("");
  /* The task whose moment is being changed, and to when. */
  const [wann, setWann] = useState<{ id: string; zeit: string } | null>(null);
  const tasks = useQuery({
    queryKey: ["backlog", a.id, false],
    queryFn: () => api<Task[]>(`/agents/${a.id}/backlog`),
    refetchInterval: 15_000,
    enabled: !alle,
  });
  /* The step a running task is at; the shell keeps this query warm. */
  const laufend = useQuery({
    queryKey: ["org-running"],
    queryFn: () => api<Laufend[] | null>("/org/running"),
    refetchInterval: 10_000,
    enabled: !alle,
  });
  const neu = () => {
    qc.invalidateQueries({ queryKey: ["backlog", a.id] });
    qc.invalidateQueries({ queryKey: ["thread", a.id] });
  };
  const anlegen = useMutation({
    mutationFn: () => post(`/agents/${a.id}/tasks`, { title: titel.trim(), body: "" }),
    onSuccess: () => {
      setTitel("");
      neu();
    },
  });
  const verwerfen = useMutation({
    mutationFn: (id: string) => post(`/tasks/${id}/cancel`),
    onSuccess: neu,
  });

  const verschieben = useMutation({
    mutationFn: (v: { id: string; until: string | null }) => post(`/tasks/${v.id}/put-off`, { until: v.until }),
    onSuccess: () => {
      setWann(null);
      neu();
    },
  });

  if (alle) {
    return (
      <>
        <button className="tm-prof-zurueck" onClick={() => zeigeAlle(false)}>
          <NavIcon name="chevron" />
          {t("team.aufgaben.zurueck")}
        </button>
        <Backlog
          agentId={a.id}
          phase={a.phase}
          canManage={darf}
          canEditBoard={canManage(me.Role, a.access)}
          onShowRecording={onShowRecording}
        />
      </>
    );
  }

  const list = tasks.data ?? [];
  const schritt = new Map((laufend.data ?? []).map((l) => [l.task_id, l]));
  const laeuft = list.filter((x) => x.state === "in_progress");
  const spaeter = list
    .filter(istSpaeter)
    .sort((x, y) => Date.parse(x.not_before!) - Date.parse(y.not_before!));
  const offen = list.filter((x) => x.state !== "in_progress" && !FERTIG.includes(x.state) && !istSpaeter(x));
  const fertig = list
    .filter((x) => FERTIG.includes(x.state))
    .sort((x, y) => Date.parse(y.updated_at) - Date.parse(x.updated_at));

  const zeile = (x: Task) => {
    const name = x.redacted ? t("agent.backlog.redactedTitle") : x.title;
    const l = schritt.get(x.id);
    return (
      <li key={x.id} className={`tm-aufg s-${x.state}`}>
        <span className="tm-aufg-punkt" aria-hidden="true" />
        <span className="tm-aufg-text">
          {onJump ? (
            <button className="tm-aufg-titel" onClick={() => onJump(x.id)} title={t("team.aufgaben.zurStelle")}>
              {name}
            </button>
          ) : (
            <span className="tm-aufg-titel">{name}</span>
          )}
          <small>
            {istSpaeter(x) ? t("team.aufgaben.kommt") : t(`status.${x.state}`, x.state)}
            {l?.step && <> · {t(`team.schritt.${l.step}`, l.step)}</>}
            {" · "}
            {l ? (
              <Dauer seit={l.since} />
            ) : istSpaeter(x) ? (
              <time dateTime={x.not_before}>
                {new Date(x.not_before!).toLocaleString(i18n.language, {
                  weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit",
                })}
              </time>
            ) : (
              <time dateTime={x.updated_at}>
                {new Date(x.updated_at).toLocaleDateString(i18n.language, { day: "numeric", month: "short" })}
              </time>
            )}
            {x.requester && x.requested_by !== me.ID && <> · {t("team.aufgaben.fuer", { name: x.requester })}</>}
            {/* Where the work came from is a technical detail. */}
            {level === "tech" && <span className="mono"> · {x.origin}</span>}
          </small>
        </span>
        {atLevel(level, "standard") && x.state !== "open" && (
          <button className="tm-prof-link" onClick={() => onShowRecording(x.id, name)}>
            {t("team.aufgaben.schritte")}
          </button>
        )}
        {darf && istSpaeter(x) && (
          <>
            <button
              className="tm-prof-link"
              disabled={verschieben.isPending}
              onClick={() => verschieben.mutate({ id: x.id, until: null })}
            >
              {t("team.aufgaben.jetzt")}
            </button>
            <button
              className="tm-prof-link"
              aria-expanded={wann?.id === x.id}
              onClick={() => setWann(wann?.id === x.id ? null : { id: x.id, zeit: lokal(new Date(x.not_before!)) })}
            >
              {t("team.aufgaben.verschieben")}
            </button>
          </>
        )}
        {darf && !FERTIG.includes(x.state) && (
          <button
            className="tm-prof-link"
            disabled={verwerfen.isPending}
            onClick={() => {
              if (confirm(t("agent.backlog.discardConfirm", { title: name }))) verwerfen.mutate(x.id);
            }}
          >
            {t("agent.backlog.discard")}
          </button>
        )}
        {wann?.id === x.id && (
          <form
            className="tm-aufg-wann"
            onSubmit={(e) => {
              e.preventDefault();
              if (wann.zeit) verschieben.mutate({ id: x.id, until: new Date(wann.zeit).toISOString() });
            }}
          >
            <input
              type="datetime-local"
              aria-label={t("team.aufgaben.wann")}
              value={wann.zeit}
              min={lokal(new Date())}
              onChange={(e) => setWann({ id: x.id, zeit: e.target.value })}
            />
            <button className="btn primary sm" disabled={!wann.zeit || verschieben.isPending}>
              {t("agent.files.save")}
            </button>
          </form>
        )}
      </li>
    );
  };
  const gruppe = (titel: string, eintraege: Task[]) =>
    eintraege.length > 0 && (
      <section className="tm-aufg-gruppe" aria-label={titel}>
        <h3>{titel}</h3>
        <ul>{eintraege.map(zeile)}</ul>
      </section>
    );

  return (
    <div className="tm-aufgaben">
      {darf && !a.killed && (
        <form
          className="tm-aufg-neu"
          onSubmit={(e) => {
            e.preventDefault();
            if (titel.trim() && !anlegen.isPending) anlegen.mutate();
          }}
        >
          <input
            value={titel}
            onChange={(e) => setTitel(e.target.value)}
            placeholder={t("team.aufgaben.neu", { name: a.display_name })}
            aria-label={t("team.aufgaben.neu", { name: a.display_name })}
          />
          <button className="btn primary sm" disabled={!titel.trim() || anlegen.isPending}>
            {t("team.aufgaben.anlegen")}
          </button>
        </form>
      )}
      {(anlegen.isError || verwerfen.isError || verschieben.isError) && (
        <p className="tm-fehler">{((anlegen.error ?? verwerfen.error ?? verschieben.error) as Error).message}</p>
      )}
      {tasks.isLoading && <p className="tm-leise">{t("common.loading")}</p>}
      {gruppe(t("team.aufgaben.laeuft"), laeuft)}
      {gruppe(t("team.aufgaben.offen"), offen)}
      {gruppe(t("team.aufgaben.spaeter"), spaeter)}
      <Regelmaessig agentId={a.id} darf={darf} gestoppt={!!a.killed} />
      {!tasks.isLoading && laeuft.length + offen.length + spaeter.length === 0 && (
        <p className="tm-prof-hinweis">{t("team.aufgaben.nichtsOffen")}</p>
      )}
      {gruppe(t("team.aufgaben.erledigt"), fertig.slice(0, KURZ))}
      <button className="tm-prof-link" onClick={() => zeigeAlle(true)}>
        {t("team.panel.alleAufgaben")}
      </button>
    </div>
  );
}
