import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, del, post, put, type AgentNotices, type MyConnections, type NoticeRef, type NoticeSettings } from "../api";
import { Modal } from "../components/Modal";
import { KontoDialog } from "./Konten";

/* What an agent looks at by itself for the person who is reading this (#986):
   their mail, their calendar, what was left open. Everybody decides that for
   themselves, and nobody else sees it. */

const pfad = (agentId: string) => `/agents/${agentId}/notices`;

export const useHinweise = (agentId: string) =>
  useQuery({ queryKey: ["notices", agentId], queryFn: () => api<AgentNotices>(pfad(agentId)), retry: false, refetchInterval: 60_000 });

const QUELLEN = ["mail", "calendar", "conversation", "work"] as const;
const ARTEN = { reply: "kindReply", appointment: "kindAppointment", unfinished: "kindUnfinished", other: "kindOther" } as const;
const FEHLER: Record<string, string> = { no_model: "errNoModel", budget: "errBudget", refused: "errRefused", failed: "errFailed" };

const einstellungen = ({ on, look_at, begins, quiet_from, quiet_until, per_day }: AgentNotices): NoticeSettings => ({
  on, look_at, begins, quiet_from, quiet_until, per_day,
});

function useSpeichern(agentId: string, fertig?: () => void) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (s: NoticeSettings) => put<AgentNotices>(pfad(agentId), s),
    onSuccess: (d) => {
      qc.setQueryData(["notices", agentId], d);
      fertig?.();
    },
  });
}

export function HinweisDialog({ agentId, name, daten, onClose }: { agentId: string; name: string; daten: AgentNotices; onClose: () => void }) {
  const { t } = useTranslation();
  const [s, setS] = useState(einstellungen(daten));
  const speichern = useSpeichern(agentId, onClose);
  const um = (feld: "look_at" | "begins", wert: string, an: boolean) =>
    setS({ ...s, [feld]: an ? [...s[feld], wert] : s[feld].filter((x) => x !== wert) });
  const wahl = (feld: "look_at" | "begins", wert: string, text: string) => (
    <label key={wert}>
      <input type="checkbox" checked={s[feld].includes(wert)} onChange={(e) => um(feld, wert, e.target.checked)} />
      {text}
    </label>
  );
  const stunde = (feld: "quiet_from" | "quiet_until", text: string) => (
    <label>
      {text}
      <select value={s[feld]} onChange={(e) => setS({ ...s, [feld]: Number(e.target.value) })}>
        {Array.from({ length: 24 }, (_, h) => (
          <option key={h} value={h}>{`${String(h).padStart(2, "0")}:00`}</option>
        ))}
      </select>
    </label>
  );
  return (
    <Modal title={t("notices.title")} onClose={onClose} size="sm">
      <form
        className="lg-form"
        onSubmit={(e) => {
          e.preventDefault();
          speichern.mutate({ ...s, on: true });
        }}
      >
        <fieldset className="hw-wahl">
          <legend>{t("notices.lookAt", { name })}</legend>
          {QUELLEN.map((q) => wahl("look_at", q, t(`notices.${q}`)))}
        </fieldset>
        <fieldset className="hw-wahl">
          <legend>{t("notices.begins", { name })}</legend>
          {Object.entries(ARTEN).map(([art, text]) => wahl("begins", art, t(`notices.${text}`)))}
          <p className="tm-prof-hinweis">{t("notices.beginsHint", { name })}</p>
        </fieldset>
        <div className="hw-ruhe">
          {stunde("quiet_from", t("notices.quietFrom"))}
          {stunde("quiet_until", t("notices.quietUntil"))}
        </div>
        {s.quiet_from === s.quiet_until && <p className="tm-prof-hinweis">{t("notices.quietNone")}</p>}
        <label>
          {t("notices.perDay")}
          <select value={s.per_day} onChange={(e) => setS({ ...s, per_day: Number(e.target.value) })}>
            {Array.from({ length: 10 }, (_, i) => <option key={i} value={i + 1}>{i + 1}</option>)}
          </select>
        </label>
        <p className="tm-prof-hinweis">{t("notices.together")}</p>
        <p className="tm-prof-hinweis">{t("notices.cost", { name })}</p>
        {speichern.error && <p className="tm-fehler" role="alert">{(speichern.error as Error).message}</p>}
        <div className="lg-knoepfe">
          <button type="button" className="btn sm" onClick={onClose}>{t("modal.cancel")}</button>
          <button className="btn primary sm" disabled={speichern.isPending || s.look_at.length === 0}>
            {t(daten.on ? "team.profil.speichern" : "notices.turnOn")}
          </button>
        </div>
      </form>
    </Modal>
  );
}

export function HinweiseInhalt({ agentId, name, daten, offen, onOffen }: {
  agentId: string;
  name: string;
  daten: AgentNotices;
  offen: boolean;
  onOffen: (auf: boolean) => void;
}) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const [konto, setKonto] = useState<string | null>(null);
  const aus = useSpeichern(agentId);
  const wieder = useMutation({
    mutationFn: (id: string) => del<AgentNotices>(`${pfad(agentId)}/muted/${id}`),
    onSuccess: (d) => qc.setQueryData(["notices", agentId], d),
  });
  const ohneKonto = daten.on && ((daten.look_at.includes("mail") && !daten.mail) || (daten.look_at.includes("calendar") && !daten.calendar));
  const konten = useQuery({ queryKey: ["connections"], queryFn: () => api<MyConnections>("/me/connections"), enabled: ohneKonto });
  const fehler = (aus.error ?? wieder.error) as Error | null;
  const uhr = (h: number) => String(h);
  return (
    <>
      {daten.on ? (
        <div className="tm-sekt-liste">
          <div className="tm-sekt-zeile">
            <span>
              {t("notices.sums", { list: QUELLEN.filter((q) => daten.look_at.includes(q)).map((q) => t(`notices.${q}`)).join(" · ") })}
              <small>
                {daten.quiet_from === daten.quiet_until
                  ? t("notices.sumNoQuiet", { n: daten.per_day })
                  : t("notices.sumQuiet", { from: uhr(daten.quiet_from), until: uhr(daten.quiet_until), n: daten.per_day })}
              </small>
              {daten.error && FEHLER[daten.error] && <small className="pf-fehler">{t(`notices.${FEHLER[daten.error]}`, { name })}</small>}
            </span>
            <button className="tm-prof-link" disabled={aus.isPending} onClick={() => aus.mutate({ ...einstellungen(daten), on: false })}>
              {t("notices.turnOff")}
            </button>
          </div>
          {ohneKonto && (
            <div className="tm-sekt-zeile">
              <span>{t("notices.needAccount", { name })}</span>
              {konten.data?.offered.map((p) => (
                <button key={p} className="tm-prof-link" onClick={() => setKonto(p)}>{p === "google" ? "Google" : "Microsoft"}</button>
              ))}
            </div>
          )}
        </div>
      ) : (
        <p className="tm-prof-hinweis">{t("notices.off", { name })}</p>
      )}
      {daten.lately.length > 0 && (
        <details className="hw-liste">
          <summary>{t("notices.lately")}</summary>
          <ul>
            {daten.lately.map((n) => (
              <li key={n.id}>
                {n.about}
                <small>
                  {t(n.state === "begun" ? "notices.begun" : "notices.said")}
                  {" · "}
                  {new Date(n.created_at).toLocaleDateString(i18n.language, { day: "numeric", month: "short" })}
                </small>
              </li>
            ))}
          </ul>
        </details>
      )}
      {daten.muted.length > 0 && (
        <div className="hw-liste">
          <h4>{t("notices.muted")}</h4>
          <ul>
            {daten.muted.map((m) => (
              <li key={m.id}>
                {m.about}
                <button className="tm-prof-link" aria-label={`${t("notices.unmute")}: ${m.about}`} disabled={wieder.isPending} onClick={() => wieder.mutate(m.id)}>
                  {t("notices.unmute")}
                </button>
              </li>
            ))}
          </ul>
        </div>
      )}
      {fehler && <p className="tm-fehler" role="alert">{fehler.message}</p>}
      {offen && <HinweisDialog agentId={agentId} name={name} daten={daten} onClose={() => onOffen(false)} />}
      {konto && <KontoDialog provider={konto} agent={{ id: agentId, name }} onClose={() => setKonto(null)} />}
    </>
  );
}

/** Under a message the agent wrote unasked: nothing more about this. */
export function NichtMehrMelden({ agentId, name, liste }: { agentId: string; name: string; liste: NoticeRef[] }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [weg, setWeg] = useState<string[]>([]);
  const stumm = useMutation({
    mutationFn: (id: string) => post<AgentNotices>(`${pfad(agentId)}/${id}/mute`),
    onSuccess: (d, id) => {
      setWeg((v) => [...v, id]);
      qc.setQueryData(["notices", agentId], d);
    },
  });
  const rest = liste.filter((n) => !weg.includes(n.id));
  return (
    <div className="hw-stumm">
      {rest.map((n) => (
        <button key={n.id} className="tm-antworten" aria-label={t("notices.muteAbout", { about: n.about })} disabled={stumm.isPending} onClick={() => stumm.mutate(n.id)}>
          {liste.length > 1 ? t("notices.muteAbout", { about: n.about }) : t("notices.mute")}
        </button>
      ))}
      {weg.length > 0 && <small role="status">{t("notices.mutedNow", { name })}</small>}
      {stumm.error && <small className="tm-fehler" role="alert">{(stumm.error as Error).message}</small>}
    </div>
  );
}

/** The notices on a message of a conversation, which carries them as text. */
export function hinweiseAus(meta?: Record<string, string>): NoticeRef[] {
  try {
    const v: unknown = JSON.parse(meta?.notices ?? "[]");
    return Array.isArray(v) ? (v as NoticeRef[]) : [];
  } catch {
    return [];
  }
}
