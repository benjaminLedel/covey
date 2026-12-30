import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, del, post, ROLES } from "../api";
import type { Invitation } from "../invitations";
import { useSignupState } from "../public/signupState";
import { Refused } from "./Refused";

/* Inviting people into the organisation (#1026), beside creating them. */
function useSend(onSent?: (i: Invitation) => void) {
  const qc = useQueryClient();
  const { i18n } = useTranslation();
  return useMutation({
    mutationFn: (v: { email: string; role: string }) => post<Invitation>("/org/invitations", { ...v, lang: i18n.language }),
    onSuccess: (i) => {
      qc.invalidateQueries({ queryKey: ["invitations"] });
      onSent?.(i);
    },
  });
}

export function InviteForm({ onSent, onCancel }: { onSent: (email: string) => void; onCancel: () => void }) {
  const { t } = useTranslation();
  const [email, setEmail] = useState("");
  const [role, setRole] = useState("member");
  const { state, loading } = useSignupState();
  const send = useSend((i) => onSent(i.email));
  return (
    <form
      className="card mb-4"
      aria-label={t("invite.title")}
      onSubmit={(e) => {
        e.preventDefault();
        send.mutate({ email: email.trim(), role });
      }}
    >
      <div className="flex gap-3 items-end flex-wrap">
        <div className="flex-1 min-w-48">
          <label htmlFor="invite-email">{t("users.email")}</label>
          <input id="invite-email" type="email" value={email} onChange={(e) => setEmail(e.target.value)} required autoFocus />
        </div>
        <div className="min-w-40">
          <label htmlFor="invite-role">{t("users.role")}</label>
          <select id="invite-role" value={role} onChange={(e) => setRole(e.target.value)}>
            {ROLES.map((r) => (
              <option key={r} value={r}>
                {t(`role.${r}`, r)}
              </option>
            ))}
          </select>
        </div>
        <button className="btn primary" disabled={send.isPending}>
          {t("invite.send")}
        </button>
        <button type="button" className="btn" onClick={onCancel}>
          {t("users.cancel")}
        </button>
      </div>
      <p className="muted text-xs mt-2 mb-0">{t(!loading && state.mode === "off" && !state.sso_only ? "invite.closedHint" : "invite.desc")}</p>
      <Refused of={send} />
    </form>
  );
}

export function OpenInvitations() {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const open = useQuery({ queryKey: ["invitations"], queryFn: () => api<Invitation[]>("/org/invitations"), retry: false }).data ?? [];
  const again = useSend();
  const withdraw = useMutation({
    mutationFn: (id: string) => del(`/org/invitations/${id}`),
    onSettled: () => qc.invalidateQueries({ queryKey: ["invitations"] }),
  });
  if (open.length === 0) return null;
  const busy = again.isPending || withdraw.isPending;
  return (
    <section className="mt-4" aria-label={t("invite.pending")}>
      <div className="muted text-xs mb-2">{t("invite.pending")}</div>
      <div className="card member-list">
        {open.map((i) => (
          <div key={i.id} className="member-row flex items-center gap-2 flex-wrap">
            <div className="flex-1 min-w-0">
              <div className="text-sm font-medium truncate">{i.email}</div>
              <div className="muted text-xs">
                {new Date(i.expires_at) < new Date()
                  ? t("invite.expired")
                  : t("invite.expires", { date: new Date(i.expires_at).toLocaleDateString(i18n.language, { day: "numeric", month: "long" }) })}
              </div>
            </div>
            <span className="ntag">{t(`role.${i.role}`, i.role)}</span>
            <button className="btn sm" disabled={busy} onClick={() => again.mutate({ email: i.email, role: i.role })}>
              {t("invite.again")}
            </button>
            <button className="btn sm" disabled={busy} onClick={() => withdraw.mutate(i.id)}>
              {t("invite.withdraw")}
            </button>
          </div>
        ))}
      </div>
      <Refused<unknown> of={[again, withdraw]} />
    </section>
  );
}
