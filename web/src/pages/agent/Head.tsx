import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { post, isDraft, type Agent } from "../../api";
import { PhaseBadge } from "../../components/PhaseBadge";
import { HireDialog } from "../../components/HireDialog";
import { canKill, canManage } from "./roles";
import { Refused } from "../../components/Refused";

/* What the head of an agent says and offers. The agent page and the panel
 * beside the conversation both show it, so it is written once. */

export function AgentState({ agent: a }: { agent: Agent }) {
  const { t } = useTranslation();
  return (
    <>
      {isDraft(a) ? (
        <span className="badge state st-draft">{t("dashboard.draftBadge")}</span>
      ) : a.wake_trouble && !a.killed ? (
        /* Not `schläft`: this agent is trying to wake up and cannot.
           The reason belongs next to the state — an error that only the
           raw recording data knows will not be read (#139). */
        <span
          className="badge state st-wake-failed"
          title={t("agent.wakeFailedWhy", { n: a.wake_trouble.failures, err: a.wake_trouble.error ?? "" })}
        >
          {t("status.wakeFailed")}
        </span>
      ) : (
        <span className={`badge state st-${a.killed ? "killed" : a.status}`}>
          {t(`status.${a.killed ? "killed" : a.status}`, a.status)}
        </span>
      )}
      {(a.status === "working" || a.status === "triage" || a.status === "triggered") && (
        <span className="live-dot" title={t("agent.sandbox")} />
      )}
      {/* The status says `triggered`; what the agent is waiting for
          only the phase tells — and on a fresh host that is the longest
          wait the platform has. */}
      {a.phase && <PhaseBadge phase={a.phase} />}
    </>
  );
}

/** Wake, hire, stop and resume — as far as this seat may. */
export function AgentActions({ agent: a, role }: { agent: Agent; role: string }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [hiring, setHiring] = useState(false);
  const act = useMutation({
    mutationFn: (action: string) => post(`/agents/${a.id}/${action}`),
    onSettled: () => {
      qc.invalidateQueries({ queryKey: ["agent", a.id] });
      qc.invalidateQueries({ queryKey: ["agents"] });
    },
  });
  return (
    <>
      {/* A draft has no first day — `wecken` would be the wrong button
          where `einstellen` stands. */}
      {canManage(role, a.access) && !isDraft(a) && (
        <button className="btn sm" onClick={() => act.mutate("wake")}>
          {t("agent.wake")}
        </button>
      )}
      {canManage(role, a.access) && isDraft(a) && (
        <button className="btn sm primary" onClick={() => setHiring(true)}>
          {t("hire.action")}
        </button>
      )}
      {/* Kill switch only for one that can run. Stopping a draft
          is not an action — it has not started. */}
      {canKill(role, a.access) && !isDraft(a) &&
        (a.killed ? (
          <button className="btn sm" onClick={() => act.mutate("resume")}>
            {t("agent.resume")}
          </button>
        ) : (
          <button className="btn sm danger" onClick={() => act.mutate("kill")} title="Kill-Switch">
            {t("agent.stop")}
          </button>
        ))}
      <Refused of={act} className="text-xs w-full" />
      {hiring && <HireDialog agent={a} onClose={() => setHiring(false)} />}
    </>
  );
}

export function DraftBanner({ agent }: { agent: Agent }) {
  const { t } = useTranslation();
  if (!isDraft(agent)) return null;
  return (
    <div className="card mb-4">
      <div className="text-sm" style={{ fontWeight: 600, marginBottom: 2 }}>
        {t("hire.bannerTitle")}
      </div>
      <p className="muted text-xs" style={{ maxWidth: 640 }}>{t("hire.bannerLead")}</p>
    </div>
  );
}
