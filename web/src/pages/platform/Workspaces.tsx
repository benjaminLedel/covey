import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { useNavigate } from "react-router";
import { api, patch, post, put, type ListedWorkspace, type Principal, type Setting } from "../../api";
import { Modal } from "../../components/Modal";
import Section from "../../components/Section";
import { fmtUSD } from "../../format";
import PlatformHeader from "./Header";
import MailServer from "../MailServer";
import ModelAccess from "./ModelAccess";

/** The personal workspaces of this installation (#948): whether there are any,
 *  which access they work on, and how much each may use. What is in them is
 *  not shown here; the way in asks for a reason and tells the person. */

const ON = "personal.workspaces";
const LIMIT = "personal.limit_usd";
const TOTAL = "personal.total_limit_usd";
const CONTACT = "personal.upgrade_contact";
/* What applies without a number of one's own (agents.MaxPersonalAgents). */
const AGENTS = "3";

export default function Workspaces({ me }: { me: Principal }) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const settings = useQuery({ queryKey: ["platform", "settings"], queryFn: () => api<Setting[]>("/platform/settings") });
  const list = useQuery({
    queryKey: ["platform", "workspaces"],
    queryFn: () => api<ListedWorkspace[]>("/platform/workspaces"),
  });
  const total = useQuery({
    queryKey: ["platform", "workspaces", "total"],
    queryFn: () => api<{ limit_usd: number | null; spent_usd: number }>("/platform/workspaces/total"),
  });
  const setting = (key: string) => settings.data?.find((s) => s.key === key);
  const [looking, setLooking] = useState<ListedWorkspace | null>(null);
  const save = useMutation({
    mutationFn: (v: { key: string; value: string }) => put(`/platform/settings/${v.key}`, { value: v.value }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["platform", "settings"] }),
  });
  const limit = useMutation({
    mutationFn: ({ org, ...v }: { org: string; limit_usd?: number | null; max_agents?: number | null }) =>
      patch(`/platform/workspaces/${org}`, v),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["platform", "workspaces"] }),
  });
  if (!settings.data) return <PlatformHeader />;
  const on = setting(ON)?.value !== "off";
  const standard = setting(LIMIT)?.value ?? "0";
  const error = (save.error ?? limit.error) as Error | null;

  return (
    <div>
      <PlatformHeader />
      <p className="muted text-xs mb-3" style={{ maxWidth: 640 }}>{t("personal.adminText")}</p>
      <label className="flex items-center gap-2 text-sm mb-4">
        <input
          type="checkbox"
          checked={on}
          disabled={save.isPending}
          onChange={(e) => save.mutate({ key: ON, value: e.target.checked ? "on" : "off" })}
        />
        {t("personal.adminOn")}
      </label>
      {error && <p className="danger-text text-sm" role="alert">{error.message}</p>}
      {on && (
        <>
          <ModelAccess settings={settings.data} />
          <Section title={t("personal.adminLimit")} desc={t("personal.adminLimitText")}>
            <Amount
              label={t("personal.adminLimit")}
              value={Number(standard)}
              onSave={(v) => save.mutate({ key: LIMIT, value: String(v ?? 0) })}
            />
          </Section>
          <Section title={t("personal.adminTotal")} desc={t("personal.adminTotalText")}>
            <Amount
              label={t("personal.adminTotal")}
              value={setting(TOTAL)?.value ? Number(setting(TOTAL)?.value) : null}
              standard=""
              onSave={(v) => save.mutate({ key: TOTAL, value: v === null ? "" : String(v) })}
            />
            {total.data && (
              <p className="muted text-xs">{t("personal.adminTotalSpent", { spent: fmtUSD(total.data.spent_usd) })}</p>
            )}
          </Section>
          <Section title={t("personal.adminContact")} desc={t("personal.adminContactText")}>
            <input
              key={setting(CONTACT)?.value}
              type="email"
              aria-label={t("personal.adminContact")}
              defaultValue={setting(CONTACT)?.value ?? ""}
              style={{ maxWidth: 320 }}
              onKeyDown={(e) => e.key === "Enter" && e.currentTarget.blur()}
              onBlur={(e) => {
                const next = e.target.value.trim();
                if (next !== (setting(CONTACT)?.value ?? "")) save.mutate({ key: CONTACT, value: next });
              }}
            />
          </Section>
          <MailServer platform />
          <Section title={t("personal.adminList")} desc={t("personal.adminListText")}>
            {(list.data ?? []).length === 0 && <p className="muted text-sm">{t("personal.adminNone")}</p>}
            {(list.data ?? []).map((w) => (
              <div key={w.org_id} className="ws-row">
                <span className="min-w-0 flex-1">
                  <span className="text-sm font-medium block truncate">{w.display_name || w.email}</span>
                  <span className="muted text-xs block truncate">
                    {w.email} · {t("personal.adminUse", { spent: fmtUSD(w.spent_usd), count: w.agents })}
                  </span>
                  {w.upgrade_at && (
                    <span className="text-xs block">
                      {t("personal.adminAsked", { date: new Date(w.upgrade_at).toLocaleDateString(i18n.language) })}
                      {w.upgrade_note && <>: {w.upgrade_note}</>}
                    </span>
                  )}
                </span>
                <Amount
                  label={t("personal.adminOwnLimit", { name: w.display_name || w.email })}
                  value={w.limit_usd}
                  standard={standard}
                  onSave={(limit_usd) => limit.mutate({ org: w.org_id, limit_usd })}
                />
                <Amount
                  label={t("personal.adminOwnAgents", { name: w.display_name || w.email })}
                  unit={t("personal.adminAgents")}
                  value={w.max_agents ?? null}
                  standard={AGENTS}
                  onSave={(max_agents) => limit.mutate({ org: w.org_id, max_agents })}
                />
                {w.account_id !== me.AccountID && (
                  <button className="btn sm quiet" onClick={() => setLooking(w)}>{t("personal.look")}</button>
                )}
              </div>
            ))}
          </Section>
        </>
      )}
      {looking && <Look of={looking} onClose={() => setLooking(null)} />}
    </div>
  );
}

/** An amount in dollars a month, or of what `unit` says, stored on leaving the field. Empty is the
 *  default where there is one. */
function Amount({
  label,
  unit,
  value,
  standard,
  onSave,
}: {
  label: string;
  unit?: string;
  value: number | null;
  standard?: string;
  onSave: (v: number | null) => void;
}) {
  const { t } = useTranslation();
  return (
    <span className="ws-amount">
      <input
        key={String(value)}
        type="number"
        min={0}
        step="1"
        aria-label={label}
        defaultValue={value ?? ""}
        placeholder={standard}
        onKeyDown={(e) => e.key === "Enter" && e.currentTarget.blur()}
        onBlur={(e) => {
          const raw = e.target.value.trim();
          if (raw === "" && standard === undefined) {
            e.target.value = String(value ?? 0);
            return;
          }
          const next = raw === "" ? null : Number(raw);
          if (next !== value) onSave(next);
        }}
      />
      <span className="muted text-xs">{unit ?? t("personal.perMonth")}</span>
    </span>
  );
}

function Look({ of, onClose }: { of: ListedWorkspace; onClose: () => void }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const navigate = useNavigate();
  const [reason, setReason] = useState("");
  const look = useMutation({
    mutationFn: async () => {
      await post(`/platform/workspaces/${of.org_id}/inspection`, { reason: reason.trim() });
      await post("/auth/switch-org", { org_id: of.org_id });
    },
    onSuccess: () => {
      navigate("/", { replace: true });
      void qc.resetQueries();
    },
  });
  return (
    <Modal title={t("personal.lookTitle", { name: of.display_name || of.email })} onClose={onClose} size="sm">
      <form
        onSubmit={(e) => {
          e.preventDefault();
          look.mutate();
        }}
      >
        <p className="text-sm">{t("personal.lookText")}</p>
        <label htmlFor="ws-reason">{t("personal.reason")}</label>
        <textarea id="ws-reason" rows={3} autoFocus value={reason} onChange={(e) => setReason(e.target.value)} />
        {look.isError && <p className="danger-text text-sm" role="alert">{(look.error as Error).message}</p>}
        <div className="flex gap-2 mt-3" style={{ justifyContent: "flex-end" }}>
          <button type="button" className="btn" onClick={onClose}>{t("modal.cancel")}</button>
          <button className="btn primary" disabled={reason.trim().length < 10 || look.isPending}>{t("personal.lookGo")}</button>
        </div>
      </form>
    </Modal>
  );
}
