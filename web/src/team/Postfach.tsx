import { useState, type ReactNode } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, del, patch, post, put, type AgentMailbox, type MailEndpoint, type MailFound } from "../api";
import { Modal } from "../components/Modal";

/* The mail address of an agent (#984). covey creates one on the connected
   server, or takes an access somebody has. */

export const usePostfach = (agentId: string) =>
  useQuery({ queryKey: ["mailbox", agentId], queryFn: () => api<AgentMailbox>(`/agents/${agentId}/mailbox`), retry: false, refetchInterval: 60_000 });

/** The name of an agent as the part before the @. */
export const vorschlag = (name: string) =>
  name
    .toLowerCase()
    .replace(/ä/g, "ae").replace(/ö/g, "oe").replace(/ü/g, "ue").replace(/ß/g, "ss")
    .normalize("NFKD")
    .replace(/[^a-z0-9]+/g, ".")
    .replace(/^\.+|\.+$/g, "");

const IMAP: MailEndpoint = { host: "", port: 993, security: "tls" };
const SMTP: MailEndpoint = { host: "", port: 587, security: "starttls" };

function Server({ titel, wert, setWert }: { titel: string; wert: MailEndpoint; setWert: (e: MailEndpoint) => void }) {
  const { t } = useTranslation();
  return (
    <fieldset className="pf-server">
      <label>
        {titel}
        <input value={wert.host} onChange={(e) => setWert({ ...wert, host: e.target.value })} autoCapitalize="none" spellCheck={false} />
      </label>
      <label>
        {t("mailbox.port")}
        <input
          value={wert.port || ""}
          inputMode="numeric"
          aria-label={`${titel}, ${t("mailbox.port")}`}
          onChange={(e) => setWert({ ...wert, port: Number(e.target.value.replace(/\D/g, "").slice(0, 5)) })}
        />
      </label>
      <label>
        {t("mailbox.security")}
        <select
          value={wert.security}
          aria-label={`${titel}, ${t("mailbox.security")}`}
          onChange={(e) => setWert({ ...wert, security: e.target.value as MailEndpoint["security"] })}
        >
          <option value="tls">TLS</option>
          <option value="starttls">STARTTLS</option>
        </select>
      </label>
    </fieldset>
  );
}

export function PostfachDialog({ agentId, name, domain, onClose }: { agentId: string; name: string; domain: string; onClose: () => void }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [neu, setNeu] = useState(domain !== "");
  const [vorne, setVorne] = useState(vorschlag(name));
  const [adresse, setAdresse] = useState("");
  const [passwort, setPasswort] = useState("");
  const [benutzer, setBenutzer] = useState("");
  const [imap, setImap] = useState(IMAP);
  const [smtp, setSmtp] = useState(SMTP);
  const [prueft, setPrueft] = useState(false);
  const suchen = useMutation({
    mutationFn: () => post<MailFound>(`/agents/${agentId}/mailbox/find`, { address: adresse.trim() }),
    onSuccess: (f) => {
      setImap(f.imap ?? IMAP);
      setSmtp(f.smtp ?? SMTP);
      setBenutzer(f.user && f.user !== adresse.trim().toLowerCase() ? f.user : "");
    },
  });
  const speichern = useMutation({
    mutationFn: () =>
      neu
        ? post(`/agents/${agentId}/mailbox`, { name: vorne.trim() })
        : put(`/agents/${agentId}/mailbox`, { address: adresse.trim(), user: benutzer.trim(), password: passwort, imap, smtp, checked: prueft }),
    onSuccess: () => {
      for (const key of ["mailbox", "config", "agent-systems", "secrets"]) qc.invalidateQueries({ queryKey: [key] });
      onClose();
    },
  });
  const f = suchen.data;
  const hand = !neu && (suchen.isSuccess || suchen.isError) && !f?.microsoft;
  const bereit = !speichern.isPending && (neu ? vorne.trim() !== "" : hand && passwort !== "" && imap.host !== "" && smtp.host !== "");
  return (
    <Modal title={t("mailbox.set")} onClose={onClose} size="sm">
      <form
        className="lg-form"
        autoComplete="off"
        onSubmit={(e) => {
          e.preventDefault();
          if (bereit) speichern.mutate();
          else if (!neu && !hand && adresse.includes("@") && !suchen.isPending) suchen.mutate();
        }}
      >
        <p className="tm-prof-hinweis">{t("mailbox.hint", { name })}</p>
        {domain !== "" && (
          <div className="seg pf-wahl" role="tablist" aria-label={t("mailbox.set")}>
            <button type="button" role="tab" aria-selected={neu} className={neu ? "active" : ""} onClick={() => setNeu(true)}>{t("mailbox.create")}</button>
            <button type="button" role="tab" aria-selected={!neu} className={neu ? "" : "active"} onClick={() => setNeu(false)}>{t("mailbox.own")}</button>
          </div>
        )}
        {neu ? (
          <label>
            {t("mailbox.name")}
            <span className="pf-adresse">
              <input value={vorne} onChange={(e) => setVorne(e.target.value)} autoCapitalize="none" spellCheck={false} autoFocus />
              <span>@{domain}</span>
            </span>
          </label>
        ) : (
          <>
            <label>
              {t("mailbox.address")}
              <input
                type="email"
                value={adresse}
                onChange={(e) => {
                  setAdresse(e.target.value);
                  suchen.reset();
                }}
                autoComplete="off"
                autoFocus
              />
            </label>
            {f?.microsoft && <p className="tm-prof-hinweis">{t("mailbox.microsoft")}</p>}
            {hand && (
              <>
                <label>
                  {t("mailbox.password")}
                  <input type="password" value={passwort} onChange={(e) => setPasswort(e.target.value)} autoComplete="new-password" aria-describedby="pf-pw" autoFocus />
                </label>
                <p className="tm-prof-hinweis" id="pf-pw">{t("mailbox.passwordHint", { name })}</p>
                {!(f?.imap && f.smtp) && <p className="tm-prof-hinweis">{t("mailbox.notFound")}</p>}
                <Server titel={t("mailbox.imap")} wert={imap} setWert={setImap} />
                <Server titel={t("mailbox.smtp")} wert={smtp} setWert={setSmtp} />
                <label>
                  {t("mailbox.user")}
                  <input value={benutzer} onChange={(e) => setBenutzer(e.target.value)} autoCapitalize="none" spellCheck={false} />
                </label>
                <label className="wa-fragen">
                  <input type="checkbox" checked={prueft} onChange={(e) => setPrueft(e.target.checked)} aria-describedby="pf-pruef" />
                  {t("mailbox.checked")}
                </label>
                <p className="tm-prof-hinweis" id="pf-pruef">{t("mailbox.checkedHint")}</p>
              </>
            )}
          </>
        )}
        {speichern.error && <p className="tm-fehler" role="alert">{(speichern.error as Error).message}</p>}
        <div className="lg-knoepfe">
          <button type="button" className="btn sm" onClick={onClose}>{t("modal.cancel")}</button>
          {neu || hand ? (
            <button className="btn primary sm" disabled={!bereit}>{t(neu ? "mailbox.give" : "mailbox.connect")}</button>
          ) : (
            <button className="btn primary sm" disabled={!adresse.includes("@") || suchen.isPending || f?.microsoft}>
              {t(suchen.isPending ? "mailbox.finding" : "mailbox.find")}
            </button>
          )}
        </div>
      </form>
    </Modal>
  );
}

export function PostfachInhalt({ agentId, name, daten, offen, onOffen, entfernen }: {
  agentId: string;
  name: string;
  daten: AgentMailbox;
  offen: boolean;
  onOffen: (auf: boolean) => void;
  entfernen: (key: string, tun: () => void) => ReactNode;
}) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const neu = () => {
    for (const key of ["mailbox", "config", "agent-systems", "secrets"]) qc.invalidateQueries({ queryKey: [key] });
  };
  const weg = useMutation({ mutationFn: () => del(`/agents/${agentId}/mailbox`), onSettled: neu });
  const wecken = useMutation({ mutationFn: (wake: string) => patch(`/agents/${agentId}/mailbox`, { wake }), onSettled: neu });
  const m = daten.mailbox;
  const fehler = (weg.error ?? wecken.error) as Error | null;
  return (
    <>
      {m ? (
        <>
          <div className="tm-sekt-liste">
            <div className="tm-sekt-zeile">
              <span>
                <b className="pf-mail">{m.address}</b>
                {m.error ? (
                  <small className="pf-fehler">{t("mailbox.failed", { reason: m.error })}</small>
                ) : (
                  m.seen_at && <small>{t("mailbox.seen", { time: new Date(m.seen_at).toLocaleString(i18n.language, { dateStyle: "short", timeStyle: "short" }) })}</small>
                )}
              </span>
              {daten.may_change && entfernen("mailbox", () => weg.mutate())}
            </div>
            <label className="tm-sekt-zeile pf-wecken">
              <span>{t("mailbox.wake")}</span>
              <select value={m.wake} disabled={!daten.may_change || wecken.isPending} onChange={(e) => wecken.mutate(e.target.value)}>
                <option value="known">{t("mailbox.wakeKnown")}</option>
                <option value="all">{t("mailbox.wakeAll")}</option>
                <option value="off">{t("mailbox.wakeOff")}</option>
              </select>
            </label>
          </div>
          {m.automatic && daten.may_change && <p className="tm-prof-hinweis">{t("mailbox.offHint")}</p>}
        </>
      ) : (
        <p className="tm-prof-hinweis">{t(daten.may_change ? "mailbox.empty" : "mailbox.emptyOther", { name })}</p>
      )}
      {fehler && <p className="tm-fehler" role="alert">{fehler.message}</p>}
      {offen && <PostfachDialog agentId={agentId} name={name} domain={daten.domain} onClose={() => onOffen(false)} />}
    </>
  );
}
