import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, del, post, put } from "../api";
import { ConfirmDialog, Modal } from "../components/Modal";

/* The repository an organisation is connected to (#982): connect it, look at
   what it would change, apply exactly that. */

interface Connection {
  provider: "github" | "gitlab";
  url: string;
  branch: string;
  subdir: string;
  has_token: boolean;
  applied_commit: string;
  applied_at: string | null;
  applied_by: string;
  last_error: string;
  last_error_at: string | null;
}

interface Plan {
  commit: { id: string; title: string };
  steps: { op: "add" | "change" | "remove"; object: string; detail?: string }[];
  kept: string[];
  warnings: string[];
  fingerprint: string;
}

const PATH = "/org/repository";
const short = (commit: string) => commit.slice(0, 8);
const SIGN = { add: "+", change: "~", remove: "−" } as const;

/** always: also where nothing is connected yet. */
export default function OrgRepository({ always }: { always: boolean }) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const q = useQuery({ queryKey: ["org-repository"], queryFn: () => api<{ connection: Connection | null }>(PATH), retry: false });
  const [form, setForm] = useState(false);
  const [sure, setSure] = useState(false);
  const plan = useMutation({ mutationFn: () => post<Plan>(`${PATH}/plan`) });
  // An apply can touch every page, so everything read before is stale.
  const renew = () => void qc.invalidateQueries();
  const remove = useMutation({ mutationFn: () => del(PATH), onSuccess: () => { setSure(false); renew(); } });
  if (!q.data) return null;
  const c = q.data.connection;
  if (!c && !always) return null;
  const when = (at: string) => new Date(at).toLocaleString(i18n.language, { dateStyle: "medium", timeStyle: "short" });
  return (
    <div className="card mb-4">
      <h2 className="text-sm mb-1" style={{ fontWeight: 600 }}>{t("orgRepo.title")}</h2>
      <p className="muted text-xs mt-0 mb-2" style={{ maxWidth: 640 }}>{t("orgRepo.desc")}</p>
      {c && (
        <>
          <p className="text-sm mt-0 mb-1" style={{ overflowWrap: "anywhere" }}>
            <a href={c.url} target="_blank" rel="noreferrer">{c.url.replace(/^https:\/\//, "")}</a>
            <span className="muted">{` · ${c.branch}${c.subdir ? ` · ${c.subdir}/` : ""}`}</span>
          </p>
          <p className="muted text-xs mt-0 mb-2">
            {c.applied_at
              ? t("orgRepo.applied", { commit: short(c.applied_commit), date: when(c.applied_at), name: c.applied_by })
              : t("orgRepo.never")}
          </p>
          {c.last_error && c.last_error_at && (
            <p className="danger-text text-xs mt-0 mb-2" style={{ maxWidth: 640 }}>
              {t("orgRepo.failed", { date: when(c.last_error_at) })} {c.last_error}
            </p>
          )}
        </>
      )}
      <div className="flex gap-2 flex-wrap">
        {c && (
          <button className="btn primary sm" disabled={plan.isPending} onClick={() => plan.mutate()}>
            {t(plan.isPending ? "orgRepo.reading" : "orgRepo.look")}
          </button>
        )}
        <button className="btn sm" onClick={() => setForm(true)}>{t(c ? "orgRepo.change" : "orgRepo.connect")}</button>
        {c && <button className="btn sm" onClick={() => setSure(true)}>{t("orgRepo.disconnect")}</button>}
      </div>
      {plan.error && <p className="danger-text text-sm mb-0" role="alert" style={{ whiteSpace: "pre-wrap" }}>{(plan.error as Error).message}</p>}
      {form && <Form have={c} onClose={() => setForm(false)} onSaved={() => { plan.reset(); renew(); }} />}
      {plan.data && (
        <PlanDialog plan={plan.data} onClose={() => plan.reset()} onApplied={renew} again={() => plan.mutate()} />
      )}
      {sure && (
        <ConfirmDialog
          title={t("orgRepo.disconnect")}
          confirmLabel={t("orgRepo.disconnect")}
          danger={false}
          pending={remove.isPending}
          onConfirm={() => remove.mutate()}
          onClose={() => { setSure(false); remove.reset(); }}
        >
          {t("orgRepo.disconnectHint")}
          {remove.error && <span className="danger-text block mt-2" role="alert">{(remove.error as Error).message}</span>}
        </ConfirmDialog>
      )}
    </div>
  );
}

function Form({ have, onClose, onSaved }: { have: Connection | null; onClose: () => void; onSaved: () => void }) {
  const { t } = useTranslation();
  const [v, setV] = useState({
    url: have?.url ?? "", branch: have?.branch ?? "main", subdir: have?.subdir ?? "",
    provider: have?.provider ?? ("" as "" | Connection["provider"]), token: "",
  });
  // Left empty, a stored token stays.
  const save = useMutation({
    mutationFn: () => put(PATH, { ...v, token: v.token || (have?.has_token ? undefined : "") }),
    onSuccess: () => { onSaved(); onClose(); },
  });
  const ready = v.url.trim() !== "" && !save.isPending;
  const field = (key: "url" | "branch" | "subdir" | "token", placeholder?: string) => (
    <label>
      {t(`orgRepo.${key}`)}
      <input
        type={key === "token" ? "password" : "text"}
        value={v[key]}
        placeholder={placeholder}
        autoComplete={key === "token" ? "new-password" : "off"}
        autoCapitalize="none"
        spellCheck={false}
        onChange={(e) => setV({ ...v, [key]: e.target.value })}
      />
    </label>
  );
  return (
    <Modal title={t("orgRepo.title")} onClose={onClose} size="sm">
      <form className="lg-form" autoComplete="off" onSubmit={(e) => { e.preventDefault(); if (ready) save.mutate(); }}>
        {field("url", "https://github.com/acme/covey-config")}
        <label>
          {t("orgRepo.provider")}
          <select value={v.provider} onChange={(e) => setV({ ...v, provider: e.target.value as typeof v.provider })}>
            <option value="">{t("orgRepo.byAddress")}</option>
            <option value="github">GitHub</option>
            <option value="gitlab">GitLab</option>
          </select>
        </label>
        {field("branch")}
        {field("subdir")}
        {field("token", have?.has_token ? t("mailbox.server.kept") : undefined)}
        <p className="tm-prof-hinweis">{t("orgRepo.tokenHint")}</p>
        {save.error && <p className="tm-fehler" role="alert">{(save.error as Error).message}</p>}
        <div className="lg-knoepfe">
          <button type="button" className="btn sm" onClick={onClose}>{t("modal.cancel")}</button>
          <button className="btn primary sm" disabled={!ready}>{t("orgRepo.connect")}</button>
        </div>
      </form>
    </Modal>
  );
}

function PlanDialog({ plan, onClose, onApplied, again }: { plan: Plan; onClose: () => void; onApplied: () => void; again: () => void }) {
  const { t } = useTranslation();
  const apply = useMutation({
    mutationFn: () => post<{ changes: number; warnings: string[] }>(`${PATH}/commits/${plan.commit.id}/apply`, { fingerprint: plan.fingerprint }),
    // Also after a failure: what was done until then stays.
    onSettled: onApplied,
  });
  const list = (title: string, lines: string[]) =>
    lines.length > 0 && (
      <details className="mt-3" open={title === t("orgRepo.warnings")}>
        <summary className="text-sm">{title}</summary>
        <ul className="text-xs muted" style={{ paddingLeft: 18, overflowWrap: "anywhere" }}>{lines.map((l, i) => <li key={i}>{l}</li>)}</ul>
      </details>
    );
  const nothing = plan.steps.length === 0;
  return (
    <Modal
      title={t("orgRepo.planTitle")}
      onClose={onClose}
      footer={
        apply.isSuccess || nothing ? (
          <button className="btn sm" onClick={onClose}>{t("modal.close")}</button>
        ) : (
          <>
            <button className="btn sm" onClick={onClose}>{t("modal.cancel")}</button>
            {apply.isError ? (
              <button className="btn primary sm" onClick={() => { apply.reset(); again(); }}>{t("orgRepo.lookAgain")}</button>
            ) : (
              <button className="btn primary sm" disabled={apply.isPending} onClick={() => apply.mutate()}>
                {t(apply.isPending ? "orgRepo.applying" : "orgRepo.apply", { count: plan.steps.length })}
              </button>
            )}
          </>
        )
      }
    >
      <p className="muted text-xs mt-0"><code>{short(plan.commit.id)}</code> {plan.commit.title}</p>
      {apply.isSuccess ? (
        <>
          <p className="text-sm" role="status">{t("orgRepo.done", { count: apply.data.changes })}</p>
          {list(t("orgRepo.warnings"), apply.data.warnings)}
        </>
      ) : (
        <>
          {nothing ? (
            <p className="text-sm">{t("orgRepo.nothing")}</p>
          ) : (
            <ul className="text-sm" style={{ listStyle: "none", padding: 0, margin: 0 }}>
              {plan.steps.map((s, i) => (
                <li key={i} className="flex gap-2 py-1" style={{ overflowWrap: "anywhere" }}>
                  <span aria-label={t(`orgRepo.op.${s.op}`)} title={t(`orgRepo.op.${s.op}`)} style={{ width: 12, flexShrink: 0 }}>{SIGN[s.op]}</span>
                  <span style={{ minWidth: 0 }}>{s.object}{s.detail && <span className="muted">{`: ${s.detail}`}</span>}</span>
                </li>
              ))}
            </ul>
          )}
          {list(t("orgRepo.warnings"), plan.warnings)}
          {list(t("orgRepo.kept"), plan.kept)}
          {!nothing && <p className="muted text-xs mt-3 mb-0">{t("orgRepo.applyHint")}</p>}
        </>
      )}
      {apply.error && <p className="danger-text text-sm" role="alert">{(apply.error as Error).message}</p>}
    </Modal>
  );
}
