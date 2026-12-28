import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import type { TFunction } from "i18next";
import { useTranslation } from "react-i18next";
import { api, del, post, type Routine } from "../api";
import { fmtDelta } from "../format";

/** How often, in the reader's language. */
export function rhythmus(r: Routine, t: TFunction, lang: string): string {
  const { days, weekdays, month_day: day, clock: time } = r.parts;
  if (r.every_seconds) return t("agent.heartbeat.schedule_interval", { delta: fmtDelta(r.every_seconds * 1000) });
  if (day) return t("team.aufgaben.taktMonat", { day, time });
  if (weekdays?.length) {
    if (weekdays.join() === "1,2,3,4,5") return t("team.aufgaben.taktWerktags", { time });
    /* 1 January 2023 was a Sunday; the week is told from Monday on. */
    const name = new Intl.DateTimeFormat(lang, { weekday: weekdays.length === 1 ? "long" : "short" });
    const names = [...weekdays].sort((a, b) => ((a + 6) % 7) - ((b + 6) % 7)).map((d) => name.format(new Date(2023, 0, 1 + d)));
    return t("team.aufgaben.taktWochentage", { days: names.join(", "), time });
  }
  if ((days ?? 1) > 1) return t("team.aufgaben.taktTage", { n: days, time });
  return t("agent.heartbeat.schedule_daily", { time });
}

/** What the agent repeats on its own account (#957), beside its tasks. What
 *  stands in HEARTBEAT.md is set in the profile. */
export default function Regelmaessig({ agentId, darf, gestoppt }: { agentId: string; darf: boolean; gestoppt: boolean }) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const liste = useQuery({
    queryKey: ["routines", agentId],
    queryFn: () => api<Routine[]>(`/agents/${agentId}/routines`),
    refetchInterval: 15_000,
  });
  const neu = () => {
    qc.invalidateQueries({ queryKey: ["routines", agentId] });
    qc.invalidateQueries({ queryKey: ["backlog", agentId] });
  };
  const starten = useMutation({
    mutationFn: (id: string) => post(`/agents/${agentId}/routines/${id}/run`),
    onSettled: neu,
  });
  const beenden = useMutation({
    mutationFn: (id: string) => del(`/agents/${agentId}/routines/${id}`),
    onSettled: neu,
  });
  const fehler = (starten.error ?? beenden.error) as Error | null;
  if (!liste.data?.length) return null;
  const titel = t("team.aufgaben.regelmaessig");
  return (
    <section className="tm-aufg-gruppe" aria-label={titel}>
      <h3>{titel}</h3>
      {fehler && <p className="tm-fehler">{fehler.message}</p>}
      <ul>
        {liste.data.map((r) => {
          const name = r.redacted ? t("agent.backlog.redactedTitle") : r.title;
          return (
            <li key={r.id} className="tm-aufg s-open">
              <span className="tm-aufg-punkt" aria-hidden="true" />
              <span className="tm-aufg-text">
                <span className="tm-aufg-titel">{name}</span>
                <small>
                  {rhythmus(r, t, i18n.language)}
                  {" · "}
                  <time dateTime={r.next_at}>
                    {t("team.aufgaben.naechstesMal", {
                      when: new Date(r.next_at).toLocaleString(i18n.language, {
                        weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit",
                      }),
                    })}
                  </time>
                </small>
              </span>
              {darf && !gestoppt && (
                <button
                  className="tm-prof-link"
                  disabled={starten.isPending || r.pending}
                  onClick={() => starten.mutate(r.id)}
                >
                  {t("team.aufgaben.jetztLauf")}
                </button>
              )}
              {darf && (
                <button
                  className="tm-prof-link"
                  disabled={beenden.isPending}
                  onClick={() => {
                    if (confirm(t("team.aufgaben.beendenFrage", { title: name }))) beenden.mutate(r.id);
                  }}
                >
                  {t("team.aufgaben.beenden")}
                </button>
              )}
            </li>
          );
        })}
      </ul>
    </section>
  );
}
