import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { useNavigate } from "react-router";
import { api, patch, post, put, type ListedWorkspace, type Principal, type Setting } from "../../api";
import { Modal } from "../../components/Modal";
import Section from "../../components/Section";
import { fmtUSD } from "../../format";
import { secretValueProps } from "../../noAutofill";
import PlatformHeader from "./Header";

/** The personal workspaces of this installation (#948): whether there are any,
 *  which access they work on, and how much each may use. What is in them is
 *  not shown here; the way in asks for a reason and tells the person. */

const ON = "personal.workspaces";
const LIMIT = "personal.limit_usd";
const KEY = "personal.anthropic_api_key";

export default function Workspaces({ me }: { me: Principal }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const settings = useQuery({ queryKey: ["platform", "settings"], queryFn: () => api<Setting[]>("/platform/settings") });
  const list = useQuery({
    queryKey: ["platform", "workspaces"],
    queryFn: () => api<ListedWorkspace[]>("/platform/workspaces"),
  });
  const setting = (key: string) => settings.data?.find((s) => s.key === key);
  const [key, setKey] = useState("");
  const [looking, setLooking] = useState<ListedWorkspace | null>(null);
  const save = useMutation({
    mutationFn: (v: { key: string; value: string }) => put(`/platform/settings/${v.key}`, { value: v.value }),
    onSuccess: (_, v) => {
      if (v.key === KEY) setKey("");
      void qc.invalidateQueries({ queryKey: ["platform", "settings"] });
    },
  });
  const limit = useMutation({
    mutationFn: (v: { org: string; usd: number | null }) => patch(`/platform/workspaces/${v.org}`, { limit_usd: v.usd }),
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
          <Section title={t("personal.adminKey")} desc={t("personal.adminKeyText")}>
            <form
              className="flex items-center gap-2 flex-wrap"
              onSubmit={(e) => {
                e.preventDefault();
                save.mutate({ key: KEY, value: key.trim() });
              }}
            >
              <input
                {...secretValueProps}
                type="password"
                value={key}
                aria-label={t("personal.adminKey")}
                placeholder={setting(KEY)?.set ? t("personal.adminKeySet") : "sk-ant-api…"}
                onChange={(e) => setKey(e.target.value)}
                style={{ width: 320 }}
              />
              <button className="btn" disabled={!key.trim() || save.isPending}>{t("platform.save")}</button>
              {setting(KEY)?.set && (
                <button type="button" className="btn quiet danger" onClick={() => save.mutate({ key: KEY, value: "" })}>
                  {t("personal.adminKeyRemove")}
                </button>
              )}
            </form>
          </Section>
          <Section title={t("personal.adminLimit")} desc={t("personal.adminLimitText")}>
            <Amount
              label={t("personal.adminLimit")}
              value={Number(standard)}
              onSave={(v) => save.mutate({ key: LIMIT, value: String(v ?? 0) })}
            />
          </Section>
          <Section title={t("personal.adminList")} desc={t("personal.adminListText")}>
            {(list.data ?? []).length === 0 && <p className="muted text-sm">{t("personal.adminNone")}</p>}
            {(list.data ?? []).map((w) => (
              <div key={w.org_id} className="ws-row">
                <span className="min-w-0 flex-1">
                  <span className="text-sm font-medium block truncate">{w.display_name || w.email}</span>
                  <span className="muted text-xs block truncate">
                    {w.email} · {t("personal.adminUse", { spent: fmtUSD(w.spent_usd), count: w.agents })}
                  </span>
                </span>
                <Amount
                  label={t("personal.adminOwnLimit", { name: w.display_name || w.email })}
                  value={w.limit_usd}
                  standard={standard}
                  onSave={(usd) => limit.mutate({ org: w.org_id, usd })}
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

/** An amount in dollars a month, stored on leaving the field. Empty is the
 *  default where there is one. */
function Amount({
  label,
  value,
  standard,
  onSave,
}: {
  label: string;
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
      <span className="muted text-xs">{t("personal.perMonth")}</span>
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
