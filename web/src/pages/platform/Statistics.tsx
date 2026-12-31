import { useState, type ReactNode } from "react";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, type PlatformStats } from "../../api";
import Section from "../../components/Section";
import { fmtBytes, fmtCount, fmtUSD } from "../../format";
import PlatformHeader from "./Header";

/** How the installation is doing, across organisations (#1053). Figures and
 *  names only: nothing here comes out of a task or a conversation. */
export default function Statistics() {
  const { t, i18n } = useTranslation();
  const [days, setDays] = useState<7 | 30>(7);
  const stats = useQuery({
    queryKey: ["platform", "statistics", days],
    queryFn: () => api<PlatformStats>(`/platform/statistics?days=${days}`),
    placeholderData: (before) => before,
  });
  const s = stats.data;
  const ago = (iso: string) => {
    const hours = Math.floor((Date.now() - new Date(iso).getTime()) / 3_600_000);
    const f = new Intl.RelativeTimeFormat(i18n.language, { numeric: "always" });
    return hours < 48 ? f.format(-hours, "hour") : f.format(-Math.floor(hours / 24), "day");
  };
  const looked = s && s.heartbeats.runs > 0 ? Math.round((s.heartbeats.looked / s.heartbeats.runs) * 100) : 0;
  const nothingStuck = s && s.paused.length + s.waiting.length + s.queues.length === 0;

  return (
    <div>
      <PlatformHeader />
      <p className="muted text-xs mb-3" style={{ maxWidth: 640 }}>{t("platform.stats.desc")}</p>
      <div className="flex gap-2 mb-4" role="group" aria-label={t("platform.stats.period")}>
        {([7, 30] as const).map((d) => (
          <button key={d} type="button" className={`btn sm${d === days ? " primary" : ""}`} aria-pressed={d === days} onClick={() => setDays(d)}>
            {t("platform.stats.days", { count: d })}
          </button>
        ))}
      </div>
      {stats.isError && <p className="danger-text text-sm" role="alert">{(stats.error as Error).message}</p>}
      {stats.isLoading && <p className="muted text-sm">{t("common.loading")}</p>}
      {s && (
        <>
          <Section title={t("platform.stats.usage")} desc={t("platform.stats.usageDesc")}>
            <Table
              empty={t("platform.stats.noRuns")}
              head={[t("platform.stats.org"), t("platform.stats.runs"), t("platform.stats.tokens"), t("platform.stats.cost")]}
              rows={s.orgs.map((o) => [
                o.personal ? t("platform.stats.personal") : o.name, fmtCount(o.runs), fmtCount(o.tokens), fmtUSD(o.usd),
              ])}
            />
            {s.agents.length > 0 && (
              <Table
                head={[t("platform.stats.topAgents"), t("platform.stats.runs"), t("platform.stats.tokens"), t("platform.stats.cost")]}
                rows={s.agents.map((a) => [<Who key={a.id} agent={a.name} org={a.org} />, fmtCount(a.runs), fmtCount(a.tokens), fmtUSD(a.usd)])}
              />
            )}
          </Section>

          <Section title={t("platform.stats.heartbeats")} desc={t("platform.stats.heartbeatsDesc")}>
            <p className="text-sm">
              {s.heartbeats.runs === 0
                ? t("platform.stats.noRuns")
                : t("platform.stats.looked", { looked: fmtCount(s.heartbeats.looked), runs: fmtCount(s.heartbeats.runs), percent: looked })}
            </p>
          </Section>

          <Section title={t("platform.stats.failures")} desc={t("platform.stats.failuresDesc")}>
            <Table
              empty={t("platform.stats.noFailures")}
              head={[t("platform.stats.cause"), t("platform.stats.tasks"), t("platform.stats.agents")]}
              rows={s.failures.map((f) => [t(`platform.stats.causes.${f.cause}`), fmtCount(f.count), fmtCount(f.agents)])}
            />
          </Section>

          <Section title={t("platform.stats.stuck")} desc={t("platform.stats.stuckDesc")}>
            {nothingStuck && <p className="muted text-sm">{t("platform.stats.nothingStuck")}</p>}
            {s.paused.length > 0 && (
              <Table
                head={[t("platform.stats.paused"), t("platform.stats.reason")]}
                rows={s.paused.map((p, i) => [<Who key={i} agent={p.agent} org={p.org} />, p.reason])}
              />
            )}
            {s.waiting.length > 0 && (
              <Table
                head={[t("platform.stats.waiting"), t("platform.stats.since")]}
                rows={s.waiting.map((w, i) => [<Who key={i} agent={w.agent} org={w.org} />, ago(w.since)])}
              />
            )}
            {s.queues.length > 0 && (
              <Table
                head={[t("platform.stats.queues"), t("platform.stats.tasks"), t("platform.stats.oldest")]}
                rows={s.queues.map((q, i) => [<Who key={i} agent={q.agent} org={q.org} />, fmtCount(q.open), ago(q.oldest)])}
              />
            )}
          </Section>

          <Section title={t("platform.stats.storage")} desc={t("platform.stats.storageDesc")}>
            <Table
              head={[t("platform.stats.what"), t("platform.stats.size")]}
              rows={[
                ...(s.storage.total_bytes > 0
                  ? [[t("platform.stats.free"), t("platform.stats.freeOf", { free: fmtBytes(s.storage.free_bytes), total: fmtBytes(s.storage.total_bytes) })]]
                  : []),
                [t("platform.stats.database"), fmtBytes(s.storage.database_bytes)],
                ...(s.storage.store_bytes > 0 ? [[t("platform.stats.store"), fmtBytes(s.storage.store_bytes)]] : []),
              ]}
            />
            {s.storage.homes.length > 0 && (
              <Table
                head={[t("platform.stats.homes"), t("platform.stats.size")]}
                rows={s.storage.homes.map((h, i) => [<Who key={i} agent={h.agent} org={h.org} />, fmtBytes(h.bytes)])}
              />
            )}
          </Section>
        </>
      )}
    </div>
  );
}

function Who({ agent, org }: { agent: string; org: string }) {
  return (
    <>
      {agent} <span className="muted text-xs">{org}</span>
    </>
  );
}

/** The first column names, the others are figures. */
function Table({ head, rows, empty }: { head: string[]; rows: ReactNode[][]; empty?: string }) {
  if (rows.length === 0) return <p className="muted text-sm">{empty}</p>;
  return (
    <div className="mb-3" style={{ overflowX: "auto", maxWidth: 760 }}>
      <table className="tbl text-sm" style={{ width: "100%" }}>
        <thead>
          <tr>{head.map((h, i) => <th key={i} style={i > 0 ? { textAlign: "right" } : undefined}>{h}</th>)}</tr>
        </thead>
        <tbody>
          {rows.map((r, i) => (
            <tr key={i}>{r.map((c, j) => <td key={j} style={j > 0 ? { textAlign: "right" } : undefined}>{c}</td>)}</tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
