import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, post, type Agent, type Laufend, type Principal, type Task } from "../api";
import Dauer from "../components/Dauer";
import { NavIcon } from "../components/navicons";
import { atLevel, useLevel } from "../level";
import { Backlog } from "../pages/agent/Backlog";
import { canManage, canWork } from "../pages/agent/roles";

/* The agent's tasks, beside the conversation (#864): what runs, what is open,
 * what is done — and the field that gives it a new one. This is where the
 * head's task button leads; nothing about tasks stands above the messages.
 *
 * The list is the short form. The board with its columns, the search and the
 * archive are the same tab's second view, behind "all tasks". */

const FERTIG = ["done", "failed", "cancelled"];
const KURZ = 5;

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
  const offen = list.filter((x) => x.state !== "in_progress" && !FERTIG.includes(x.state));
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
            {t(`status.${x.state}`, x.state)}
            {l?.step && <> · {t(`team.schritt.${l.step}`, l.step)}</>}
            {" · "}
            {l ? (
              <Dauer seit={l.since} />
            ) : (
              <time dateTime={x.updated_at}>
                {new Date(x.updated_at).toLocaleDateString(i18n.language, { day: "numeric", month: "short" })}
              </time>
            )}
            {/* Where the work came from is a technical detail. */}
            {level === "tech" && <span className="mono"> · {x.origin}</span>}
          </small>
        </span>
        {atLevel(level, "standard") && x.state !== "open" && (
          <button className="tm-prof-link" onClick={() => onShowRecording(x.id, name)}>
            {t("team.aufgaben.schritte")}
          </button>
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
      {(anlegen.isError || verwerfen.isError) && (
        <p className="tm-fehler">{((anlegen.error ?? verwerfen.error) as Error).message}</p>
      )}
      {tasks.isLoading && <p className="tm-leise">{t("common.loading")}</p>}
      {gruppe(t("team.aufgaben.laeuft"), laeuft)}
      {gruppe(t("team.aufgaben.offen"), offen)}
      {!tasks.isLoading && laeuft.length + offen.length === 0 && (
        <p className="tm-prof-hinweis">{t("team.aufgaben.nichtsOffen")}</p>
      )}
      {gruppe(t("team.aufgaben.erledigt"), fertig.slice(0, KURZ))}
      <button className="tm-prof-link" onClick={() => zeigeAlle(true)}>
        {t("team.panel.alleAufgaben")}
      </button>
    </div>
  );
}
