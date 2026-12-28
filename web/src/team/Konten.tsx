import { useEffect, useRef, useState } from "react";
import { useMutation, useQuery, useQueryClient, type QueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link, useNavigate } from "react-router";
import { api, del, post, put, type Agent, type Connection, type MyConnections } from "../api";
import { Modal } from "../components/Modal";
import Section from "../components/Section";

/* A person's own Google and Microsoft accounts (#985). An agent works in one
   for tasks this person gave it, once they shared it with that agent. */

const HOLEN = { queryKey: ["connections"], queryFn: () => api<MyConnections>("/me/connections") };

const NAME: Record<string, string> = { google: "Google", microsoft: "Microsoft" };
/* Where the provider lists the apps with access. */
const dort = (provider: string, email: string) =>
  provider === "google"
    ? "https://myaccount.google.com/connections"
    : /@(outlook|hotmail|live|msn)\./i.test(email)
      ? "https://account.live.com/consent/Manage"
      : "https://myapps.microsoft.com";

const BEREICHE = ["mail", "calendar", "files"] as const;
type Recht = "none" | "read" | "write";
type Rechte = Record<(typeof BEREICHE)[number], Recht>;

const rechteAus = (caps: string[]): Rechte => {
  const von = (b: string): Recht => (caps.includes(`${b}:write`) ? "write" : caps.includes(`${b}:read`) ? "read" : "none");
  return { mail: von("mail"), calendar: von("calendar"), files: von("files") };
};
const alsListe = (r: Rechte) => BEREICHE.filter((b) => r[b] !== "none").map((b) => `${b}:${r[b]}`);

/* Leaves for the provider's page. Separate so that a test can watch it. */
export const weg = { zu: (url: string) => window.location.assign(url) };

function erneuern(qc: QueryClient, agentId?: string) {
  const keys = [["connections"], ["conversation"], ...(agentId ? [["thread", agentId], ["backlog", agentId]] : [])];
  for (const key of keys) qc.invalidateQueries({ queryKey: key });
}

/** Asks what an agent may do in the account and goes on to the provider. With
 *  an agent it is the answer to that agent: an account that is connected
 *  already only has to be shared. */
export function KontoDialog({ provider, agent, onClose }: { provider: string; agent?: { id: string; name: string }; onClose: () => void }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const meine = useQuery(HOLEN);
  const da = meine.data?.connections.find((c) => c.provider === provider);
  const [neu, setNeu] = useState<Partial<Rechte>>({});
  const [anders, setAnders] = useState(false);
  const rechte: Rechte = { ...(da ? rechteAus(da.capabilities) : { mail: "read", calendar: "read", files: "none" }), ...neu };
  const los = useMutation({
    mutationFn: () => post<{ url: string }>(`/me/connections/${provider}`, { capabilities: alsListe(rechte), agent_id: agent?.id }),
    onSuccess: ({ url }) => weg.zu(url),
  });
  const teilen = useMutation({
    mutationFn: () => put(`/me/connections/${provider}/agents/${agent!.id}`, {}),
    onSuccess: () => {
      erneuern(qc, agent!.id);
      onClose();
    },
  });
  const name = NAME[provider] ?? provider;
  const fehler = (meine.error ?? los.error ?? teilen.error) as Error | null;
  const nurTeilen = !!agent && !!da && !da.ended && !anders;
  const laeuft = los.isPending || los.isSuccess || teilen.isPending;
  return (
    <Modal title={t("connect.connect", { provider: name })} onClose={onClose} size="sm">
      <form
        className="lg-form"
        onSubmit={(e) => {
          e.preventDefault();
          if (nurTeilen) teilen.mutate();
          else los.mutate();
        }}
      >
        {nurTeilen ? (
          <>
            <p className="m-0">{t("connect.shareHint", { email: da.email, name: agent.name })}</p>
            <p className="tm-prof-hinweis"><Rechtetext caps={da.capabilities} /></p>
          </>
        ) : (
          <>
            {BEREICHE.map((b) => (
              <label key={b}>
                {t(`connect.${b}`)}
                <select value={rechte[b]} onChange={(e) => setNeu({ ...neu, [b]: e.target.value as Recht })}>
                  <option value="none">{t("connect.none")}</option>
                  <option value="read">{t("connect.read")}</option>
                  <option value="write">{t("connect.write")}</option>
                </select>
              </label>
            ))}
            {(rechte.mail === "write" || rechte.calendar === "write") && <p className="tm-prof-hinweis">{t("connect.writeHint")}</p>}
          </>
        )}
        <p className="tm-prof-hinweis">{t("connect.rule")}</p>
        <p className="tm-prof-hinweis">{t("connect.seen")}</p>
        {fehler && <p className="tm-fehler" role="alert">{fehler.message}</p>}
        <div className="lg-knoepfe">
          {nurTeilen ? (
            <button type="button" className="btn sm" disabled={laeuft} onClick={() => setAnders(true)}>{t("connect.change")}</button>
          ) : (
            <button type="button" className="btn sm" onClick={onClose}>{t("modal.cancel")}</button>
          )}
          <button className="btn primary sm" disabled={laeuft || !meine.isSuccess || (!nurTeilen && alsListe(rechte).length === 0)}>
            {nurTeilen ? t("connect.share", { name: agent.name }) : t("connect.go", { provider: name })}
          </button>
        </div>
      </form>
    </Modal>
  );
}

function Rechtetext({ caps }: { caps: string[] }) {
  const { t } = useTranslation();
  const r = rechteAus(caps);
  return BEREICHE.filter((b) => r[b] !== "none").map((b) => `${t(`connect.${b}`)}: ${t(`connect.${r[b]}`)}`).join(" · ");
}

/** In the account settings: what is connected, and which agents use it. */
export function MeineKonten() {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const meine = useQuery(HOLEN);
  const agenten = useQuery({ queryKey: ["agents"], queryFn: () => api<Agent[] | null>("/agents"), enabled: !!meine.data?.connections.length });
  const [offen, setOffen] = useState<string | null>(null);
  const [sicher, setSicher] = useState<string | null>(null);
  const teilen = useMutation({
    mutationFn: ({ provider, id, an }: { provider: string; id: string; an: boolean }) =>
      an ? put(`/me/connections/${provider}/agents/${id}`, {}) : del(`/me/connections/${provider}/agents/${id}`),
    onSettled: (_d, _e, v) => erneuern(qc, v.id),
  });
  const trennen = useMutation({
    mutationFn: ({ provider }: Connection) => del<{ ended: boolean }>(`/me/connections/${provider}`),
    onSettled: () => {
      setSicher(null);
      erneuern(qc);
    },
  });
  if (!meine.data) return null;
  const { offered, connections } = meine.data;
  if (offered.length === 0 && connections.length === 0) return null;
  const fehler = (teilen.error ?? trennen.error) as Error | null;
  const getrennt = trennen.isSuccess ? trennen.variables : null;
  return (
    <Section title={t("connect.title")} desc={t("connect.desc")}>
      <div className="ps-rows" id="accounts">
        {[...new Set([...connections.map((c) => c.provider), ...offered])].sort().map((p) => {
          const c = connections.find((x) => x.provider === p);
          const name = NAME[p] ?? p;
          return (
            <div key={p} role="group" aria-label={name}>
              <div className="ps-row wide">
                <span className="ps-value">
                  <span>{c ? `${name} · ${c.email}` : name}</span>
                  {c && <span className="ps-hint">{c.ended ? <span className="danger-text">{t("connect.ended")}</span> : <Rechtetext caps={c.capabilities} />}</span>}
                </span>
                <span className="flex gap-2">
                  {offered.includes(p) && (
                    <button className={c?.ended ? "btn primary sm" : "btn sm"} onClick={() => setOffen(p)}>
                      {t(!c ? "connect.button" : c.ended ? "connect.again" : "connect.change")}
                    </button>
                  )}
                  {c && (
                    <button className={sicher === p ? "btn sm danger" : "btn sm"} disabled={trennen.isPending} onClick={() => (sicher === p ? trennen.mutate(c) : setSicher(p))}>
                      {t(sicher === p ? "team.profil.wirklich" : "connect.end")}
                    </button>
                  )}
                </span>
              </div>
              {c && <Freigaben c={c} agenten={agenten.data ?? []} laeuft={teilen.isPending} teilen={(id, an) => teilen.mutate({ provider: p, id, an })} />}
              {getrennt?.provider === p && !c && (
                <p className="ps-hint" role="status">
                  {t(trennen.data?.ended ? "connect.gone" : "connect.goneHere", { provider: name })}{" "}
                  {!trennen.data?.ended && <a href={dort(p, getrennt.email)} target="_blank" rel="noreferrer">{t("connect.goneLink")}</a>}
                </p>
              )}
            </div>
          );
        })}
      </div>
      {connections.length > 0 && <p className="ps-hint">{t("connect.rule")} {t("connect.seen")}</p>}
      {fehler && <p className="tm-fehler" role="alert">{fehler.message}</p>}
      {offen && <KontoDialog provider={offen} onClose={() => setOffen(null)} />}
    </Section>
  );
}

/* The agents here to tick, and those of other organisations that have it. */
function Freigaben({ c, agenten, laeuft, teilen }: { c: Connection; agenten: Agent[]; laeuft: boolean; teilen: (id: string, an: boolean) => void }) {
  const { t } = useTranslation();
  const hier = new Set(agenten.map((a) => a.id));
  const zeilen = [
    ...agenten.map((a) => ({ id: a.id, name: a.display_name })),
    ...c.agents.filter((a) => !hier.has(a.id)).map((a) => ({ id: a.id, name: `${a.name} (${a.org})` })),
  ];
  if (zeilen.length === 0) return null;
  return (
    <fieldset className="kt-agenten">
      <legend className="ps-hint">{t(c.agents.length ? "connect.agents" : "connect.noAgents")}</legend>
      {zeilen.map((a) => (
        <label key={a.id}>
          <input type="checkbox" checked={c.agents.some((x) => x.id === a.id)} disabled={laeuft} onChange={(e) => teilen(a.id, e.target.checked)} />
          {a.name}
        </label>
      ))}
    </fieldset>
  );
}

/** Where the provider sends the person back to. The sign-in ends here, with
 *  this session: a link somebody else started connects nothing. */
export function KontoZurueck() {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const navigate = useNavigate();
  const [q] = useState(() => new URLSearchParams(window.location.search));
  const gefragt = useRef(false);
  const fertig = useMutation({
    mutationFn: () => post<{ connection: Connection; agent_id?: string }>("/me/connections/finish", { state: q.get("state") ?? "", code: q.get("code") ?? "" }),
    onSuccess: (d) => erneuern(qc, d.agent_id),
  });
  const abgelehnt = !q.get("code");
  useEffect(() => {
    if (gefragt.current) return;
    gefragt.current = true;
    // The code is good for one use and has no business in the history.
    navigate("/connect", { replace: true });
    if (!abgelehnt) fertig.mutate();
  });
  const agent = fertig.data?.agent_id;
  const fehler = abgelehnt ? t("connect.denied") : (fertig.error as Error | null)?.message;
  return (
    <div className="kt-zurueck" role={fehler ? "alert" : "status"}>
      <h1 className="page-title">
        {fehler ? t("connect.failed") : fertig.data ? t("connect.done", { email: fertig.data.connection.email }) : t("connect.finishing")}
      </h1>
      {(fehler || fertig.data) && <p className="muted">{fehler ?? t("connect.doneHint")}</p>}
      {(fehler || fertig.data) && (
        <div className="flex gap-2">
          {agent && <Link className="btn primary" to={`/team/${agent}`}>{t("connect.toAgent")}</Link>}
          <Link className={agent ? "btn" : "btn primary"} to="/profile">{t("connect.toAccount")}</Link>
        </div>
      )}
    </div>
  );
}
