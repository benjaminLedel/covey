import type { CSSProperties } from "react";
import { useTranslation } from "react-i18next";
import { post, put, type Agent } from "../api";
import Gesicht, { gefiederfarbe, vollerLook } from "../components/Gesicht";
import i18n from "../i18n";
import type { Look } from "../look";

/* The job in one's own words (#894): a sheet ready to write on, the bird
   looking over its edge. Asleep while a ready-made role is chosen. */
export function JobBrief({
  on,
  look,
  job,
  autoFocus,
  onFocus,
  onChange,
}: {
  on: boolean;
  look: Look;
  job: string;
  autoFocus?: boolean;
  onFocus?: () => void;
  onChange: (job: string) => void;
}) {
  const { t } = useTranslation();
  return (
    <div
      className={`na-stage na-brief${on ? "" : " off"}`}
      style={{ "--feder": gefiederfarbe(vollerLook("covey", look).plumage) } as CSSProperties}
    >
      <Gesicht
        schluessel="covey"
        look={look}
        zustand={!on ? "sleeping" : job.trim() ? "thinking" : "waiting"}
        groesse={84}
      />
      <textarea
        rows={5}
        autoFocus={autoFocus}
        value={job}
        aria-label={t("dashboard.guided.roleLabel")}
        placeholder={t("newAgent.example", { text: t("dashboard.guided.rolePlaceholder") })}
        onFocus={onFocus}
        onChange={(e) => onChange(e.target.value)}
      />
    </div>
  );
}

/** An agent from its described job: a draft, with the words as its brief. */
export async function createDescribed(who: { slug: string; display_name: string; look: Look }, job: string) {
  const agent = await post<Agent>("/agents", who);
  const soul = `# ${who.display_name}\n\n## ${i18n.t("dashboard.guided.configRole")}\n${job.trim()}\n`;
  await put(`/agents/${agent.id}/config`, { files: { "SOUL.md": soul } });
  return agent;
}
