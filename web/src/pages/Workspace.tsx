import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link } from "react-router";
import { api, type Agent } from "../api";
import Section from "../components/Section";
import Upgrade from "../components/Upgrade";
import { fmtUSD } from "../format";
import { useWorkspace } from "../personal";

/* The one settings page of a personal workspace: what it may use, how many
 * agents it has room for, where they work, and who has looked in. */
export default function Workspace() {
  const { t, i18n } = useTranslation();
  const space = useWorkspace().data;
  const agents = useQuery({ queryKey: ["agents"], queryFn: () => api<Agent[] | null>("/agents") });
  if (!space) return null;
  const part = space.limit_usd > 0 ? Math.min(100, Math.round((space.spent_usd / space.limit_usd) * 100)) : 0;
  const when = (iso: string) => new Date(iso).toLocaleString(i18n.language, { dateStyle: "medium", timeStyle: "short" });
  return (
    <div className="ps-page">
      <h1 className="page-title">{t("personal.title")}</h1>
      <p className="muted text-sm mt-1 mb-4">{t("personal.lead")}</p>

      <Section title={t("personal.usage")} desc={t("personal.usageText")}>
        {space.connected && space.limit_usd > 0 ? (
          <>
            <div className="ws-meter" role="img" aria-label={t("team.profil.anteil", { n: part })}>
              <i className={part >= 80 ? "hoch" : undefined} style={{ width: `${part}%` }} />
            </div>
            <p className="text-sm">
              {t("personal.spent", {
                spent: fmtUSD(space.spent_usd),
                limit: fmtUSD(space.limit_usd),
                date: new Date(space.renews_at).toLocaleDateString(i18n.language, { day: "numeric", month: "long" }),
              })}
            </p>
            {space.full && (
              <p className="text-sm" role="status">
                {t("personal.allUsedUp", {
                  date: new Date(space.renews_at).toLocaleDateString(i18n.language, { day: "numeric", month: "long" }),
                })}
              </p>
            )}
          </>
        ) : (
          <p className="text-sm">{t(space.connected ? "personal.notOpen" : "personal.notConnected")}</p>
        )}
      </Section>

      <Section title={t("nav.agents")} desc={t("personal.agentsText")}>
        <p className="text-sm">
          {t("personal.agentsCount", { have: agents.data?.length ?? 0, max: space.max_agents })}{" "}
          <Link to="/agents">{t("personal.toAgents")}</Link>
        </p>
      </Section>

      {space.upgrade && <Upgrade askedAt={space.upgrade_at} />}

      <Section title={t("personal.looks")} desc={t("personal.looksText")}>
        {space.inspections.length === 0 ? (
          <p className="muted text-sm">{t("personal.looksNone")}</p>
        ) : (
          <ul className="ws-looks">
            {space.inspections.map((l) => (
              <li key={l.id}>
                <span className="text-sm">{l.reason}</span>
                <span className="muted text-xs">
                  {l.inspector} · {when(l.created_at)}
                </span>
              </li>
            ))}
          </ul>
        )}
      </Section>
    </div>
  );
}
