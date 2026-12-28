import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, put } from "../api";
import { MESSENGER } from "../team/Messenger";

type OrgMessengers = { channels: string[]; approvals: boolean; offered: string[] };

/** Whether people of this organisation may write with its agents from a
 *  messenger (#987). Not shown while the operator has set none up. */
export function OrgMessengerSettings({ canEdit }: { canEdit: boolean }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const q = useQuery({ queryKey: ["org-messengers"], queryFn: () => api<OrgMessengers>("/org/messengers") });
  const save = useMutation({
    mutationFn: (body: Omit<OrgMessengers, "offered">) => put<OrgMessengers>("/org/messengers", body),
    onSuccess: (d) => {
      qc.setQueryData(["org-messengers"], d);
      qc.invalidateQueries({ queryKey: ["messengers"] });
    },
  });
  if (!q.data) return null;
  const { channels, approvals, offered } = q.data;
  const shown = [...new Set([...offered, ...channels])];
  if (shown.length === 0) return null;
  return (
    <div className="card mb-4">
      <h2 className="text-sm mb-1" style={{ fontWeight: 600 }}>{t("messenger.title")}</h2>
      <p className="muted text-xs mt-0 mb-2" style={{ maxWidth: 640 }}>{t("messenger.orgDesc")}</p>
      <div className="kt-agenten">
        {shown.map((c) => (
          <label key={c}>
            <input
              type="checkbox"
              checked={channels.includes(c)}
              disabled={!canEdit || save.isPending}
              onChange={(e) => save.mutate({ approvals, channels: e.target.checked ? [...channels, c] : channels.filter((x) => x !== c) })}
            />
            {t("messenger.allow", { messenger: MESSENGER[c] ?? c })}
          </label>
        ))}
        <label>
          <input type="checkbox" checked={approvals} disabled={!canEdit || !channels.length || save.isPending} onChange={(e) => save.mutate({ channels, approvals: e.target.checked })} />
          {t("messenger.approvals")}
        </label>
      </div>
      <p className="muted text-xs m-0">{t("messenger.approvalsHint")}</p>
      {save.error && <p className="danger-text text-sm" role="alert">{(save.error as Error).message}</p>}
    </div>
  );
}
