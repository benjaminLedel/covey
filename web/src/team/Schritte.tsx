import { useMemo, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, type RecordingEvent } from "../api";
import { stepsOf, type Step } from "../components/ActivityFeed";
import { NavIcon } from "../components/navicons";
import { atLevel, useChatLevel } from "../level";

/* The steps of a piece of work, in the conversation where its answer stands
 * (#864). How much of them shows is the person's level:
 *
 *   simple    nothing — the conversation says "working" and then the answer
 *   standard  one quiet line, "<n> steps", that unfolds
 *   tech      the steps unfolded, each with its command
 *
 * They are read off the agent's recording. One request covers the newest
 * events of the agent, which is where the tasks of a conversation one is
 * looking at lie; a task older than that window is fetched once it is
 * unfolded. A seat that may not read the recording gets no line at all. */

const FENSTER = 500;

/** The steps per task, from the newest events of the agent's recording. */
export function useSchritte(agentId: string, an: boolean, laeuft: boolean) {
  const q = useQuery({
    queryKey: ["recording", agentId, null],
    queryFn: () => api<RecordingEvent[] | null>(`/agents/${agentId}/recording`),
    enabled: an,
    retry: false,
    refetchInterval: laeuft ? 4_000 : false,
    staleTime: 20_000,
  });
  return useMemo(() => {
    const jeAufgabe = new Map<string, RecordingEvent[]>();
    const list = q.data ?? [];
    for (const e of list) {
      if (!e.task_id) continue;
      const g = jeAufgabe.get(e.task_id);
      if (g) g.push(e);
      else jeAufgabe.set(e.task_id, [e]);
    }
    /* A full window starts in the middle of a task: its count would be too
       small, so that one is left to be fetched whole. */
    if (list.length >= FENSTER) {
      const angeschnitten = list.find((e) => e.task_id)?.task_id;
      if (angeschnitten) jeAufgabe.delete(angeschnitten);
    }
    const out = new Map<string, Step[]>();
    jeAufgabe.forEach((events, id) => out.set(id, stepsOf(events)));
    /* A window that is not full is the whole recording: a task without
       events in it took no step, and that is known, not open. */
    const ganz = !!q.data && list.length < FENSTER;
    const keine: Step[] = [];
    return {
      schritte: (taskId: string) => out.get(taskId) ?? (ganz ? keine : undefined),
      /* Until the recording is there, or where this seat may not read it,
         the conversation shows no line for the steps. */
      gesperrt: q.isError || !q.data,
    };
  }, [q.data, q.isError]);
}

const VORSCHAU = 8;

export default function Schritte({
  agentId,
  taskId,
  bekannt,
  laeuft,
}: {
  agentId: string;
  taskId: string;
  /** The steps, where the window of the recording holds the task. */
  bekannt?: Step[];
  /** The task is being worked on right now. */
  laeuft: boolean;
}) {
  const { t } = useTranslation();
  const level = useChatLevel();
  const tech = atLevel(level, "tech");
  const [gewaehlt, setGewaehlt] = useState<boolean | null>(null);
  const [alle, setAlle] = useState(false);
  const offen = gewaehlt ?? (tech && !!bekannt);
  const nach = useQuery({
    queryKey: ["recording", agentId, taskId],
    queryFn: () => api<RecordingEvent[] | null>(`/agents/${agentId}/recording?task_id=${taskId}`),
    enabled: offen && !bekannt,
    retry: false,
  });
  const steps = bekannt ?? (nach.data ? stepsOf(nach.data) : undefined);
  /* A task that is done and took no step has nothing to unfold. */
  if (steps && steps.length === 0 && !laeuft) return null;

  const gezeigt = steps && !alle && steps.length > VORSCHAU ? steps.slice(-VORSCHAU) : (steps ?? []);
  const titel = laeuft
    ? t("chat.stepsRunning")
    : steps
      ? t("chat.steps", { count: steps.length })
      : t("chat.stepsShow");
  return (
    <div className={`tm-schritte${laeuft ? " laeuft" : ""}`}>
      <button className="tm-schritte-kopf" aria-expanded={offen} onClick={() => setGewaehlt(!offen)}>
        {titel}
        <NavIcon name="chevron" />
      </button>
      {offen && (
        <div className="tm-schritte-liste">
          {nach.isLoading && <p className="tm-leise">{t("common.loading")}</p>}
          {steps && steps.length > gezeigt.length && (
            <button className="tm-schritte-alle" onClick={() => setAlle(true)}>
              {t("chat.stepsAll", { n: steps.length })}
            </button>
          )}
          {gezeigt.map((s) => {
            /* An open call in a task that has ended was cut off, not running. */
            const state = s.state === "run" && !laeuft ? "done" : s.state;
            return (
              <div key={s.key} className={`tm-schritt s-${state}${tech ? " tech" : ""}`}>
                <span className="tm-schritt-punkt" aria-hidden="true" />
                <span className="tm-schritt-name">{s.name}</span>
                {tech ? (
                  <>
                    <span className="tm-schritt-stand">{t(`chat.stepState.${state}`)}</span>
                    {s.detail && <code>{s.detail.length > 600 ? `${s.detail.slice(0, 600)} …` : s.detail}</code>}
                  </>
                ) : (
                  state === "failed" && <span className="tm-schritt-stand">{t("chat.stepState.failed")}</span>
                )}
              </div>
            );
          })}
          {(nach.isError || (steps && steps.length === 0)) && <p className="tm-leise">{t("chat.stepsNone")}</p>}
        </div>
      )}
    </div>
  );
}
