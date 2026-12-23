import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link } from "react-router";
import { allTasks, api, isColleague, post, type Agent, type Principal } from "../api";
import Gesicht from "../components/Gesicht";
import { Markdown } from "../components/Markdown";
import PlaceViews from "../components/PlaceViews";
import { canWork } from "./agent/roles";

/* Every agent's tasks in one list (#926), as the apps have it: what is open
   and what is done, who has it, and a new one for whoever is picked. */
export default function Tasks({ me }: { me: Principal }) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const [finished, setFinished] = useState(false);
  const [open, setOpen] = useState("");
  const [title, setTitle] = useState("");
  const [to, setTo] = useState("");
  const agents = useQuery({ queryKey: ["agents"], queryFn: () => api<Agent[] | null>("/agents"), staleTime: 60_000 });
  const running = useQuery({ queryKey: ["all-tasks", "open"], queryFn: () => allTasks(false), refetchInterval: 15_000 });
  const done = useQuery({ queryKey: ["all-tasks", "finished"], queryFn: () => allTasks(true), enabled: finished, refetchInterval: 30_000 });
  const shown = finished ? done : running;
  const list = shown.data ?? [];
  const byId = new Map((agents.data ?? []).map((a) => [a.id, a]));
  const takers = (agents.data ?? [])
    .filter((a) => isColleague(a) && !a.killed && canWork(me.Role, a.access))
    .sort((a, b) => a.display_name.localeCompare(b.display_name));

  const create = useMutation({
    mutationFn: () => post(`/agents/${to}/tasks`, { title: title.trim(), body: "" }),
    onSuccess: () => {
      setTitle("");
      setFinished(false);
      qc.invalidateQueries({ queryKey: ["all-tasks"] });
    },
  });
  const error = create.error ?? shown.error;

  return (
    <div className="ort">
      <div className="ort-kopf">
        <PlaceViews place="tasks" view="tasks" />
      </div>
      {takers.length > 0 && (
        <form
          className="ort-neu"
          onSubmit={(e) => {
            e.preventDefault();
            if (title.trim() && to && !create.isPending) create.mutate();
          }}
        >
          <input className="input" value={title} onChange={(e) => setTitle(e.target.value)} placeholder={t("place.newTask")} aria-label={t("place.newTask")} />
          <select className="input" value={to} onChange={(e) => setTo(e.target.value)} aria-label={t("place.giveTo")}>
            <option value="">{t("place.giveTo")}</option>
            {takers.map((a) => (
              <option key={a.id} value={a.id}>
                {a.display_name}
              </option>
            ))}
          </select>
          <button className="btn primary" type="submit" disabled={!title.trim() || !to || create.isPending}>
            {t("place.create")}
          </button>
        </form>
      )}
      <div className="tm-spalte-filter ort-filter" role="group" aria-label={t("place.tasks")}>
        {[false, true].map((f) => (
          <button key={String(f)} type="button" className={finished === f ? "on" : ""} aria-pressed={finished === f} onClick={() => setFinished(f)}>
            {f ? t("place.finished") : t("place.open")}
            {!f && !!running.data?.length && ` · ${running.data.length}`}
          </button>
        ))}
      </div>
      {error && <p className="danger-text text-sm">{(error as Error).message}</p>}
      {shown.isLoading && <p className="muted">{t("common.loading")}</p>}
      {shown.data !== undefined && list.length === 0 && <p className="muted">{t(finished ? "place.noFinished" : "place.noTasks")}</p>}
      <ul className="ort-liste">
        {list.map((task) => {
          const a = byId.get(task.agent_id);
          const on = open === task.id;
          const text = task.result || task.error || task.body;
          return (
            <li key={task.id}>
              <button type="button" className="ort-zeile" aria-expanded={on} onClick={() => setOpen(on ? "" : task.id)}>
                <span className={`ort-punkt s-${task.state}`} aria-hidden="true" />
                <span className="ort-text">
                  <span className="ort-titel">{task.redacted ? t("agent.backlog.redactedTitle") : task.title}</span>
                  <span className="ort-unten">
                    {t(`status.${task.state}`, task.state)} ·{" "}
                    {new Date(task.updated_at).toLocaleDateString(i18n.language, { day: "numeric", month: "short" })}
                  </span>
                </span>
                {a && (
                  <span className="ort-wer">
                    <Gesicht schluessel={a.slug} zustand={a.killed ? "killed" : a.status === "sleeping" ? "sleeping" : "working"} groesse={26} />
                    <span>{a.display_name}</span>
                  </span>
                )}
              </button>
              {on && (
                <div className="ort-mehr">
                  {!task.redacted && text && <Markdown text={text} />}
                  <Link className="btn sm" to={me.TeamSurface ? `/team/${task.agent_id}?zu=${task.id}` : `/agents/${task.agent_id}`}>
                    {t("place.toConversation")}
                  </Link>
                </div>
              )}
            </li>
          );
        })}
      </ul>
    </div>
  );
}
