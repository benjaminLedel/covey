import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, post, put, type Agent } from "../api";
import { Refused, settled } from "./Refused";

/* Access per agent (FR-004). Three pieces:
 *   AgentAccessPanel   — who sees the agent and how; its owner changes it.
 *   OwnerHandover      — hands the agent on: its owner, or org_admin.
 *   MetaOnlyNotice     — what a seat with metadata only sees instead of the
 *                        agent's work, with break glass for security/auditor.
 *   OrgAccessSettings  — the organisation's switch, with a preview of what
 *                        it changes before anybody flips it. */

type Level = "view" | "work" | "own";
type Grant = { subject_kind: "human" | "department"; subject_id: string; level: Level };
type AccessInfo = {
  model: "open" | "scoped";
  access: "none" | "meta" | "view" | "work" | "own";
  break_glass: boolean;
  owner_id?: string;
  visibility: "private" | "department" | "org";
  visibility_level: "view" | "work";
  grants: Grant[];
};
type Chart = {
  humans: { id: string; display_name: string; email: string }[];
  departments: { id: string; name: string }[];
};

const useChart = () => useQuery({ queryKey: ["org-chart"], queryFn: () => api<Chart>("/org/chart") });

export function AgentAccessPanel({ agent, role }: { agent: Agent; role?: string }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const info = useQuery({
    queryKey: ["agent-access", agent.id],
    queryFn: () => api<AccessInfo>(`/agents/${agent.id}/access`),
  });
  const chart = useChart();
  const [draft, setDraft] = useState<Pick<AccessInfo, "visibility" | "visibility_level" | "grants"> | null>(null);
  const [kind, setKind] = useState<Grant["subject_kind"]>("human");
  const [subject, setSubject] = useState("");
  const [level, setLevel] = useState<Level>("view");
  const save = useMutation({
    mutationFn: (body: Pick<AccessInfo, "visibility" | "visibility_level" | "grants">) =>
      put(`/agents/${agent.id}/access`, body),
    onSuccess: () => {
      setDraft(null);
      qc.invalidateQueries({ queryKey: ["agent-access", agent.id] });
      qc.invalidateQueries({ queryKey: ["agent", agent.id] });
      qc.invalidateQueries({ queryKey: ["agents"] });
    },
  });

  if (!info.data) return null;
  const editable = info.data.access === "own";
  const cur = draft ?? {
    visibility: info.data.visibility,
    visibility_level: info.data.visibility_level,
    grants: info.data.grants,
  };
  const change = (patch: Partial<typeof cur>) => setDraft({ ...cur, ...patch });
  const humanName = (id: string) => {
    const h = chart.data?.humans.find((x) => x.id === id);
    return h ? h.display_name || h.email : id.slice(0, 8);
  };
  const depName = (id: string) => chart.data?.departments.find((x) => x.id === id)?.name ?? id.slice(0, 8);
  const subjects =
    kind === "human"
      ? (chart.data?.humans ?? []).map((h) => [h.id, h.display_name || h.email] as const)
      : (chart.data?.departments ?? []).map((d) => [d.id, d.name] as const);

  return (
    <div className="card mb-4">
      <h2 className="text-sm mb-1" style={{ fontWeight: 600 }}>{t("access.title")}</h2>
      <p className="muted text-xs mt-0 mb-3" style={{ maxWidth: 640 }}>
        {t("access.yours", { level: t(`access.level.${info.data.access}`) })}
        {" · "}
        {info.data.owner_id ? t("access.owner", { name: humanName(info.data.owner_id) }) : t("access.noOwner")}
      </p>
      {(editable || role === "org_admin") && (
        <OwnerHandover agent={agent} ownerId={info.data.owner_id} self={editable && role !== "org_admin"} />
      )}
      {info.data.model === "open" && (
        <p className="muted text-xs mt-0 mb-3" style={{ maxWidth: 640 }} role="note">
          {t("access.openModelNote")}
        </p>
      )}

      <div className="flex gap-2 mb-3" style={{ flexWrap: "wrap", alignItems: "center" }}>
        <label className="text-xs" htmlFor="access-visibility">{t("access.visibility")}</label>
        <select
          id="access-visibility"
          value={cur.visibility}
          disabled={!editable}
          onChange={(e) => {
            const v = e.target.value as AccessInfo["visibility"];
            change({ visibility: v, visibility_level: v === "department" ? "work" : cur.visibility_level });
          }}
        >
          {(["private", "department", "org"] as const).map((v) => (
            <option key={v} value={v}>{t(`access.vis.${v}`)}</option>
          ))}
        </select>
        {cur.visibility !== "private" && (
          <select
            aria-label={t("access.visibilityLevel")}
            value={cur.visibility_level}
            disabled={!editable}
            onChange={(e) => change({ visibility_level: e.target.value as "view" | "work" })}
          >
            <option value="view">{t("access.level.view")}</option>
            <option value="work">{t("access.level.work")}</option>
          </select>
        )}
      </div>
      <p className="muted text-xs mt-0 mb-3" style={{ maxWidth: 640 }}>{t(`access.visHint.${cur.visibility}`)}</p>

      <h3 className="text-xs mb-1" style={{ fontWeight: 600 }}>{t("access.grants")}</h3>
      {cur.grants.length === 0 ? (
        <p className="muted text-xs mt-0 mb-2">{t("access.noGrants")}</p>
      ) : (
        <ul className="mb-2" style={{ listStyle: "none", padding: 0, margin: 0 }}>
          {cur.grants.map((g, i) => (
            <li key={`${g.subject_kind}:${g.subject_id}`} className="flex gap-2 text-sm" style={{ alignItems: "center", padding: "2px 0" }}>
              <span>{g.subject_kind === "human" ? humanName(g.subject_id) : t("access.department", { name: depName(g.subject_id) })}</span>
              <span className="muted text-xs">{t(`access.level.${g.level}`)}</span>
              {editable && (
                <button
                  className="btn sm"
                  aria-label={t("access.remove")}
                  onClick={() => change({ grants: cur.grants.filter((_, j) => j !== i) })}
                >
                  {t("access.remove")}
                </button>
              )}
            </li>
          ))}
        </ul>
      )}
      {editable && (
        <div className="flex gap-2 mb-3" style={{ flexWrap: "wrap" }}>
          <select aria-label={t("access.subjectKind")} value={kind} onChange={(e) => { setKind(e.target.value as Grant["subject_kind"]); setSubject(""); }}>
            <option value="human">{t("access.person")}</option>
            <option value="department">{t("access.departmentKind")}</option>
          </select>
          <select aria-label={t("access.subject")} value={subject} onChange={(e) => setSubject(e.target.value)}>
            <option value="">{t("access.choose")}</option>
            {subjects.map(([id, name]) => (
              <option key={id} value={id}>{name}</option>
            ))}
          </select>
          <select aria-label={t("access.grantLevel")} value={level} onChange={(e) => setLevel(e.target.value as Level)}>
            {(["view", "work", "own"] as const).map((l) => (
              <option key={l} value={l}>{t(`access.level.${l}`)}</option>
            ))}
          </select>
          <button
            className="btn sm"
            disabled={!subject || cur.grants.some((g) => g.subject_kind === kind && g.subject_id === subject)}
            onClick={() => {
              change({ grants: [...cur.grants, { subject_kind: kind, subject_id: subject, level }] });
              setSubject("");
            }}
          >
            {t("access.add")}
          </button>
        </div>
      )}
      {editable && draft && (
        <div className="flex gap-2">
          <button className="btn sm primary" disabled={save.isPending} onClick={() => save.mutate(cur)}>
            {t("access.save")}
          </button>
          <button className="btn sm" onClick={() => setDraft(null)}>{t("access.discard")}</button>
        </div>
      )}
      {save.isError && <p className="text-xs" role="alert" style={{ color: "var(--text-danger)" }}>{(save.error as Error).message}</p>}
    </div>
  );
}

/** Hands an agent on to another person of the organisation. Its owner does
 *  it (and keeps afterwards only what grants give them), or org_admin — the
 *  way back for an agent whose owner has left. */
export function OwnerHandover({ agent, ownerId, self }: { agent: Agent; ownerId?: string; self: boolean }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const chart = useChart();
  const [to, setTo] = useState("");
  const hand = useMutation({
    mutationFn: (owner_id: string) => put(`/agents/${agent.id}/owner`, { owner_id }),
    onSuccess: () => {
      setTo("");
      qc.invalidateQueries({ queryKey: ["agent-access", agent.id] });
      qc.invalidateQueries({ queryKey: ["agent", agent.id] });
      qc.invalidateQueries({ queryKey: ["agents"] });
    },
  });
  const people = (chart.data?.humans ?? []).filter((h) => h.id !== ownerId);
  return (
    <div className="mb-3">
      <div className="flex gap-2" style={{ flexWrap: "wrap", alignItems: "center" }}>
        <label className="text-xs" htmlFor={`owner-${agent.id}`}>{t("access.ownerNew")}</label>
        <select id={`owner-${agent.id}`} value={to} onChange={(e) => setTo(e.target.value)}>
          <option value="">{t("access.choose")}</option>
          {people.map((h) => (
            <option key={h.id} value={h.id}>{h.display_name || h.email}</option>
          ))}
        </select>
        <button className="btn sm" disabled={!to || hand.isPending} onClick={() => hand.mutate(to)}>
          {t("access.ownerHandOn")}
        </button>
      </div>
      <p className="muted text-xs mt-1 mb-0" style={{ maxWidth: 640 }}>
        {t(self ? "access.ownerHintSelf" : "access.ownerHint")}
      </p>
      {hand.isError && <p className="text-xs" role="alert" style={{ color: "var(--text-danger)" }}>{(hand.error as Error).message}</p>}
    </div>
  );
}

/** What a seat with metadata only sees in place of the agent's work. */
export function MetaOnlyNotice({ agent, role }: { agent: Agent; role: string }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [reason, setReason] = useState("");
  const open = useMutation({
    mutationFn: () => post<{ expires_at: string }>(`/agents/${agent.id}/break-glass`, { reason }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["agent", agent.id] });
      qc.invalidateQueries({ queryKey: ["agents"] });
    },
  });
  const mayBreak = role === "security" || role === "auditor";
  return (
    <div className="card mb-4">
      <div className="text-sm" style={{ fontWeight: 600, marginBottom: 2 }}>{t("access.metaTitle")}</div>
      <p className="muted text-xs" style={{ maxWidth: 640 }}>{t("access.metaLead")}</p>
      {mayBreak && (
        <form
          className="flex gap-2 mt-2"
          style={{ flexWrap: "wrap" }}
          onSubmit={(e) => {
            e.preventDefault();
            if (reason.trim()) open.mutate();
          }}
        >
          <input
            aria-label={t("access.breakGlassReason")}
            placeholder={t("access.breakGlassReason")}
            value={reason}
            onChange={(e) => setReason(e.target.value)}
            style={{ minWidth: 280 }}
          />
          <button className="btn sm danger" type="submit" disabled={!reason.trim() || open.isPending}>
            {t("access.breakGlass")}
          </button>
        </form>
      )}
      {mayBreak && <p className="muted text-xs mt-1" style={{ maxWidth: 640 }}>{t("access.breakGlassHint")}</p>}
      {role === "org_admin" && (
        <div className="mt-2">
          {!agent.owner_id && <p className="text-xs mt-0 mb-1" style={{ maxWidth: 640 }}>{t("access.noOwner")}</p>}
          <OwnerHandover agent={agent} ownerId={agent.owner_id} self={false} />
        </div>
      )}
      {open.isError && <p className="text-xs" role="alert" style={{ color: "var(--text-danger)" }}>{(open.error as Error).message}</p>}
    </div>
  );
}

type OrgAccess = {
  model: "open" | "scoped";
  private_agents: "nobody" | "agent_owner" | "member";
  private_agent_max: number;
  private_agent_budget_usd: number;
  private_sharing: "owner" | "org_admin";
  personal_computers: boolean;
};
type Preview = {
  changes: { human_id: string; email: string; agent_id: string; agent_name: string; from: string; to: string }[];
};

/** The organisation's access model and its rules for private agents. */
export function OrgAccessSettings({ isAdmin }: { isAdmin: boolean }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const q = useQuery({ queryKey: ["org-access"], queryFn: () => api<OrgAccess>("/org/access") });
  const [preview, setPreview] = useState<Preview | null>(null);
  const load = useMutation({
    mutationFn: () => api<Preview>("/org/access/preview"),
    onSuccess: setPreview,
  });
  const save = useMutation({
    mutationFn: (body: Partial<OrgAccess>) => put<OrgAccess>("/org/access", body),
    onSuccess: () => {
      setPreview(null);
      qc.invalidateQueries({ queryKey: ["org-access"] });
      qc.invalidateQueries({ queryKey: ["agents"] });
    },
  });
  if (!q.data) return null;
  const d = q.data;
  return (
    <div className="card mb-4">
      <h2 className="text-sm mb-1" style={{ fontWeight: 600 }}>{t("access.org.title")}</h2>
      <p className="muted text-xs mt-0 mb-2" style={{ maxWidth: 640 }}>{t("access.org.hint")}</p>
      <div className="flex gap-2 mb-2" style={{ alignItems: "center", flexWrap: "wrap" }}>
        <span className="text-sm">{t(`access.org.model.${d.model}`)}</span>
        {isAdmin && d.model === "open" && !preview && (
          <button className="btn sm" disabled={load.isPending} onClick={() => load.mutate()}>
            {t("access.org.preview")}
          </button>
        )}
        {isAdmin && d.model === "scoped" && (
          <button className="btn sm" disabled={save.isPending} onClick={() => save.mutate({ model: "open" })}>
            {t("access.org.backToOpen")}
          </button>
        )}
      </div>
      <Refused of={load} />
      {preview && (
        <div className="mb-3">
          {preview.changes.length === 0 ? (
            <p className="muted text-xs">{t("access.org.noLosses")}</p>
          ) : (
            <>
              <p className="text-xs mb-1">{t("access.org.losses", { count: preview.changes.length })}</p>
              <ul className="text-xs mb-2" style={{ maxHeight: 220, overflow: "auto", margin: 0, paddingLeft: 18 }}>
                {preview.changes.map((c) => (
                  <li key={`${c.human_id}:${c.agent_id}`}>
                    {c.email} · {c.agent_name}: {t(`access.level.${c.from}`)} → {t(`access.level.${c.to}`)}
                  </li>
                ))}
              </ul>
            </>
          )}
          <div className="flex gap-2">
            <button className="btn sm primary" disabled={save.isPending} onClick={() => save.mutate({ model: "scoped" })}>
              {t("access.org.switch")}
            </button>
            <button className="btn sm" onClick={() => setPreview(null)}>{t("access.discard")}</button>
          </div>
        </div>
      )}
      <div className="flex gap-2" style={{ alignItems: "center", flexWrap: "wrap" }}>
        <label className="text-xs" htmlFor="org-private-agents">{t("access.org.private")}</label>
        <select
          id="org-private-agents"
          key={`private:${d.private_agents}:${settled(save)}`}
          defaultValue={d.private_agents}
          disabled={!isAdmin || save.isPending}
          onChange={(e) => save.mutate({ private_agents: e.target.value as OrgAccess["private_agents"] })}
        >
          {(["nobody", "agent_owner", "member"] as const).map((v) => (
            <option key={v} value={v}>{t(`access.org.privateWho.${v}`)}</option>
          ))}
        </select>
        <label className="text-xs" htmlFor="org-private-max">{t("access.org.privateMax")}</label>
        <input
          id="org-private-max"
          type="number"
          min={0}
          style={{ width: 70 }}
          key={`max:${d.private_agent_max}:${settled(save)}`}
          defaultValue={d.private_agent_max}
          disabled={!isAdmin || save.isPending}
          onBlur={(e) => {
            const n = Number(e.target.value);
            if (Number.isInteger(n) && n >= 0 && n !== d.private_agent_max) save.mutate({ private_agent_max: n });
          }}
        />
        <label className="text-xs" htmlFor="org-private-budget">{t("access.org.privateBudget")}</label>
        <input
          id="org-private-budget"
          type="number"
          min={0}
          step="any"
          style={{ width: 90 }}
          key={`budget:${d.private_agent_budget_usd}:${settled(save)}`}
          defaultValue={d.private_agent_budget_usd}
          disabled={!isAdmin || save.isPending}
          onBlur={(e) => {
            const n = Number(e.target.value);
            if (Number.isFinite(n) && n >= 0 && n !== d.private_agent_budget_usd) save.mutate({ private_agent_budget_usd: n });
          }}
        />
      </div>
      <div className="flex gap-2 mt-2" style={{ alignItems: "center", flexWrap: "wrap" }}>
        <label className="text-xs" htmlFor="org-private-sharing">{t("access.org.sharing")}</label>
        <select
          id="org-private-sharing"
          key={`sharing:${d.private_sharing}:${settled(save)}`}
          defaultValue={d.private_sharing}
          disabled={!isAdmin || save.isPending}
          onChange={(e) => save.mutate({ private_sharing: e.target.value as OrgAccess["private_sharing"] })}
        >
          <option value="org_admin">{t("access.org.sharingWho.org_admin")}</option>
          <option value="owner">{t("access.org.sharingWho.owner")}</option>
        </select>
      </div>
      <p className="muted text-xs mt-1 mb-0" style={{ maxWidth: 640 }}>{t("access.org.privateBudgetHint")}</p>
      <div className="flex gap-2 mt-2" style={{ alignItems: "center", flexWrap: "wrap" }}>
        <label className="text-xs" htmlFor="org-personal-computers">{t("computer.allowTitle")}</label>
        <select
          id="org-personal-computers"
          key={`computers:${d.personal_computers}:${settled(save)}`}
          defaultValue={d.personal_computers ? "on" : "off"}
          disabled={!isAdmin || save.isPending}
          onChange={(e) => save.mutate({ personal_computers: e.target.value === "on" })}
        >
          <option value="off">{t("computer.allowOff")}</option>
          <option value="on">{t("computer.allowOn")}</option>
        </select>
      </div>
      <p className="muted text-xs mt-1 mb-0" style={{ maxWidth: 640 }}>{t("computer.allowText")}</p>
      {save.isError && <p className="text-xs" role="alert" style={{ color: "var(--text-danger)" }}>{(save.error as Error).message}</p>}
    </div>
  );
}
