import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, del, put, type AgentLogin, type AgentSession } from "../api";
import { Modal } from "../components/Modal";
import { secretKeyProps, secretValueProps } from "../noAutofill";

/* The logins of an agent (#961). covey fills them in on their site; the agent
   never sees one, and neither does anybody who opens this again: a password
   goes in here and does not come back. */

/** The form for one login: the answer to an agent that asks for it, or one
 *  entered beforehand. With a site it is for that one only. */
export function AnmeldungDialog({ agentId, name, site, user = "", onClose }: {
  agentId: string;
  name: string;
  site?: string;
  user?: string;
  onClose: () => void;
}) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [adresse, setAdresse] = useState(site ?? "");
  const [benutzer, setBenutzer] = useState(user);
  const [passwort, setPasswort] = useState("");
  const [code, setCode] = useState("");
  const speichern = useMutation({
    mutationFn: () => put(`/agents/${agentId}/logins`, { site: adresse, username: benutzer, password: passwort, code_key: code }),
    onSuccess: () => {
      for (const key of ["logins", "thread", "backlog"]) qc.invalidateQueries({ queryKey: [key, agentId] });
      onClose();
    },
  });
  const bereit = adresse.trim() && benutzer.trim() && passwort && !speichern.isPending;
  return (
    <Modal title={site ? t("logins.forSite", { site }) : t("logins.new")} onClose={onClose} size="sm">
      <form
        className="lg-form"
        autoComplete="off"
        onSubmit={(e) => {
          e.preventDefault();
          if (bereit) speichern.mutate();
        }}
      >
        <p className="tm-prof-hinweis">{t("logins.hint", { name })}</p>
        {!site && (
          <label>
            {t("logins.site")}
            <input value={adresse} onChange={(e) => setAdresse(e.target.value)} placeholder="shop.example.org" inputMode="url" autoCapitalize="none" autoFocus {...secretKeyProps} />
          </label>
        )}
        <label>
          {t("logins.username")}
          <input value={benutzer} onChange={(e) => setBenutzer(e.target.value)} autoCapitalize="none" autoFocus={!!site} {...secretKeyProps} />
        </label>
        <label>
          {t("logins.password")}
          <input type="password" value={passwort} onChange={(e) => setPasswort(e.target.value)} {...secretValueProps} />
        </label>
        <label>
          {t("logins.codeKey")}
          <input type="password" value={code} onChange={(e) => setCode(e.target.value)} aria-describedby="lg-code" {...secretValueProps} />
        </label>
        <p className="tm-prof-hinweis" id="lg-code">{t("logins.codeHint")}</p>
        {speichern.error && <p className="tm-fehler">{(speichern.error as Error).message}</p>}
        <div className="lg-knoepfe">
          <button type="button" className="btn sm" onClick={onClose}>{t("modal.cancel")}</button>
          <button className="btn primary sm" disabled={!bereit}>{t("logins.save")}</button>
        </div>
      </form>
    </Modal>
  );
}

/** What is stored, in the profile beside the accesses. */
export function AnmeldungenListe({ agentId, name, neu, onNeu, entfernen }: {
  agentId: string;
  name: string;
  /** Whether the form for a new one is open. */
  neu: boolean;
  onNeu: (offen: boolean) => void;
  /** The profile's own button for removing something, with its question. */
  entfernen: (key: string, los: () => void) => React.ReactNode;
}) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const [aendert, setAendert] = useState<AgentLogin | null>(null);
  const liste = useQuery({ queryKey: ["logins", agentId], queryFn: () => api<AgentLogin[]>(`/agents/${agentId}/logins`), retry: false });
  const weg = useMutation({
    mutationFn: (site: string) => del(`/agents/${agentId}/logins?site=${encodeURIComponent(site)}`),
    onSettled: () => {
      for (const key of ["logins", "sessions"]) qc.invalidateQueries({ queryKey: [key, agentId] });
    },
  });
  const sitzungen = useQuery({ queryKey: ["sessions", agentId], queryFn: () => api<AgentSession[]>(`/agents/${agentId}/sessions`), retry: false });
  const abmelden = useMutation({
    mutationFn: (site: string) => del(`/agents/${agentId}/sessions?site=${encodeURIComponent(site)}`),
    onSettled: () => qc.invalidateQueries({ queryKey: ["sessions", agentId] }),
  });
  const fehler = (liste.error ?? weg.error ?? sitzungen.error ?? abmelden.error) as Error | null;
  const seit = (iso: string) => t("logins.since", { date: new Date(iso).toLocaleDateString(i18n.language, { dateStyle: "medium" }) });
  return (
    <>
      {fehler && <p className="tm-fehler">{fehler.message}</p>}
      {!!liste.data?.length && (
        <div className="tm-sekt-liste">
          {liste.data.map((l) => (
            <div key={l.site} className="tm-sekt-zeile">
              <span>
                <button className="tm-sekt-titel" onClick={() => setAendert(l)}>{l.site}</button>
                <small>{[l.username, l.code && t("logins.withCode"), l.own && t("logins.own", { name })].filter(Boolean).join(" · ")}</small>
              </span>
              {entfernen(`login:${l.site}`, () => weg.mutate(l.site))}
            </div>
          ))}
        </div>
      )}
      <p className="tm-prof-hinweis">{t(liste.data?.length ? "logins.hint" : "logins.empty", { name })}</p>
      {!!sitzungen.data?.length && (
        <>
          <h4 className="lg-bei">{t("logins.signedIn")}</h4>
          <div className="tm-sekt-liste">
            {sitzungen.data.map((s) => (
              <div key={s.site} className="tm-sekt-zeile">
                <span>
                  <b>{s.site}</b>
                  <small>{[seit(s.since), s.by && t("logins.byPerson", { person: s.by })].filter(Boolean).join(" · ")}</small>
                </span>
                {entfernen(`session:${s.site}`, () => abmelden.mutate(s.site))}
              </div>
            ))}
          </div>
          <p className="tm-prof-hinweis">{t("logins.signedInHint", { name })}</p>
        </>
      )}
      {neu && <AnmeldungDialog agentId={agentId} name={name} onClose={() => onNeu(false)} />}
      {aendert && <AnmeldungDialog agentId={agentId} name={name} site={aendert.site} user={aendert.username} onClose={() => setAendert(null)} />}
    </>
  );
}
