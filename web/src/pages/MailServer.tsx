import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, del, put, type MailServer as Server } from "../api";
import { Modal } from "../components/Modal";

/* The mail server covey creates the agents' addresses on (#984): the
 * organisation's, or the operator's for all personal workspaces. The keys are
 * never shown again; left empty they stay. */

const LEER: Server = { kind: "mailcow", domain: "" };

export default function MailServer({ platform = false }: { platform?: boolean }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const path = platform ? "/platform/mail-server" : "/org/mail-server";
  const q = useQuery({ queryKey: ["mail-server", platform], queryFn: () => api<{ server: Server | null }>(path), retry: false });
  const [open, setOpen] = useState(false);
  const [sure, setSure] = useState(false);
  const renew = () => {
    for (const key of ["mail-server", "mailbox"]) qc.invalidateQueries({ queryKey: [key] });
  };
  const remove = useMutation({ mutationFn: () => del(path), onSettled: () => { setSure(false); renew(); } });
  if (!q.data) return null;
  const s = q.data.server;
  return (
    <div className="card mb-4">
      <h2 className="text-sm mb-1" style={{ fontWeight: 600 }}>{t("mailbox.server.title")}</h2>
      <p className="muted text-xs mt-0 mb-2" style={{ maxWidth: 640 }}>{t(platform ? "mailbox.server.workspaces" : "mailbox.server.hint")}</p>
      <p className="text-sm mt-0 mb-2">
        {s ? `${s.kind === "microsoft" ? "Microsoft 365" : "mailcow"} · ${t("mailbox.server.connected", { domain: s.domain })}` : t("mailbox.server.none")}
      </p>
      <div className="flex gap-2">
        <button className="btn sm" onClick={() => setOpen(true)}>{t(s ? "mailbox.server.change" : "mailbox.server.save")}</button>
        {s && (
          <button className={sure ? "btn sm danger" : "btn sm"} disabled={remove.isPending} onClick={() => (sure ? remove.mutate() : setSure(true))}>
            {t(sure ? "team.profil.wirklich" : "mailbox.server.remove")}
          </button>
        )}
      </div>
      {remove.error && <p className="danger-text text-sm mb-0" role="alert">{(remove.error as Error).message}</p>}
      {open && <Dialog path={path} have={s} onClose={() => setOpen(false)} onSaved={renew} />}
    </div>
  );
}

function Dialog({ path, have, onClose, onSaved }: { path: string; have: Server | null; onClose: () => void; onSaved: () => void }) {
  const { t } = useTranslation();
  const [s, setS] = useState<Server>(have ?? LEER);
  const save = useMutation({ mutationFn: () => put(path, s), onSuccess: () => { onSaved(); onClose(); } });
  const ms = s.kind === "microsoft";
  const kept = have?.kind === s.kind;
  const field = (key: keyof Server, label: string, more: { secret?: boolean; placeholder?: string } = {}) => (
    <label>
      {label}
      <input
        type={more.secret ? "password" : "text"}
        value={s[key] ?? ""}
        placeholder={more.secret && kept ? t("mailbox.server.kept") : more.placeholder}
        autoComplete={more.secret ? "new-password" : "off"}
        autoCapitalize="none"
        spellCheck={false}
        onChange={(e) => setS({ ...s, [key]: e.target.value })}
      />
    </label>
  );
  const ready =
    s.domain.trim() !== "" && (kept || !!s.key) && (ms ? (kept || !!s.app) && !!s.licence && !!s.country : !!s.api) && !save.isPending;
  return (
    <Modal title={t("mailbox.server.title")} onClose={onClose} size="sm">
      <form
        className="lg-form"
        autoComplete="off"
        onSubmit={(e) => {
          e.preventDefault();
          if (ready) save.mutate();
        }}
      >
        <label>
          {t("mailbox.server.kind")}
          <select value={s.kind} onChange={(e) => setS({ kind: e.target.value as Server["kind"], domain: s.domain })}>
            <option value="mailcow">mailcow</option>
            <option value="microsoft">Microsoft 365</option>
          </select>
        </label>
        {field("domain", t("mailbox.server.domain"), { placeholder: "agents.example.org" })}
        {ms ? (
          <>
            {field("key", t("mailbox.server.setupApp"), { secret: true, placeholder: t("mailbox.server.appForm") })}
            {field("app", t("mailbox.server.mailApp"), { secret: true, placeholder: t("mailbox.server.appForm") })}
            {field("licence", t("mailbox.server.licence"))}
            {field("country", t("mailbox.server.country"), { placeholder: "DE" })}
            <p className="tm-prof-hinweis">{t("mailbox.server.msHint")}</p>
          </>
        ) : (
          <>
            {field("api", t("mailbox.server.api"), { placeholder: "https://mail.example.org" })}
            {field("key", t("mailbox.server.key"), { secret: true })}
            {field("host", t("mailbox.server.host"))}
          </>
        )}
        {save.error && <p className="tm-fehler" role="alert">{(save.error as Error).message}</p>}
        <div className="lg-knoepfe">
          <button type="button" className="btn sm" onClick={onClose}>{t("modal.cancel")}</button>
          <button className="btn primary sm" disabled={!ready}>{t("mailbox.server.save")}</button>
        </div>
      </form>
    </Modal>
  );
}
