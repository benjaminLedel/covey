import { useState, type ReactNode } from "react";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, type Agent, type AgentSystem } from "../api";
import { TargetIcon } from "../components/TargetIcon";
import { Option } from "./Option";

/* What a new agent works with, and where (#917): the systems its role brings,
   those its brief suggests, the others behind a click. The assistant that
   connects one is opened by the page — it has forms of its own and must not
   stand inside the page's. */
export function AccessStep({
  agent,
  canSetUp,
  onConnect,
  children,
}: {
  agent: Agent;
  /** Turn a system on for the organisation and hand out its key. */
  canSetUp: boolean;
  onConnect: (system: string) => void;
  /** What is still to be done about them. */
  children?: ReactNode;
}) {
  const { t } = useTranslation();
  const [all, setAll] = useState(false);
  const systems = useQuery({
    queryKey: ["agent-systems", agent.id],
    queryFn: () => api<AgentSystem[] | null>(`/agents/${agent.id}/systems`),
  });
  const list = systems.data ?? [];
  const first = list.filter((s) => s.access || s.suggested);
  const others = list.filter((s) => !s.access && !s.suggested);
  const shown = all || first.length === 0 ? [...first, ...others] : first;

  const row = (s: AgentSystem) => {
    const name = s.label || s.name;
    const given = s.access && s.enabled;
    const label = t(s.access ? "targets.wizard.open" : "team.profil.verbinden");
    return (
      <li key={s.name}>
        <TargetIcon name={s.name} kind={s.kind} category={s.category} size={20} />
        <span>
          {name}
          {!s.enabled && !canSetUp && <small>{t("agent.tooling.askToEnable")}</small>}
        </span>
        {given ? (
          <em>{t("newAgent.accessGiven")}</em>
        ) : (
          (s.enabled || canSetUp) && (
            <button type="button" className="btn sm" aria-label={`${name}: ${label}`} onClick={() => onConnect(s.name)}>
              {label}
            </button>
          )
        )}
      </li>
    );
  };

  return (
    <>
      <h1>{t("newAgent.access", { name: agent.display_name })}</h1>
      <p>{t("newAgent.accessLead")}</p>
      {systems.isError && (
        <p className="pub-error" role="alert">
          {(systems.error as Error).message}
        </p>
      )}
      {shown.length > 0 && <ul className="na-access">{shown.map(row)}</ul>}
      {!all && first.length > 0 && others.length > 0 && (
        <button type="button" className="btn sm na-all" onClick={() => setAll(true)}>
          {t("newAgent.accessAll", { n: others.length })}
        </button>
      )}
      {children}
      <p className="ob-sub">{t("computer.where", { name: agent.display_name })}</p>
      <Option on title={t("computer.inCloud")} text={t("computer.inCloudText")} onClick={() => {}} />
      <p className="ob-hint">{t("computer.fromWeb", { name: agent.display_name })}</p>
    </>
  );
}
