import PlaceViews from "../components/PlaceViews";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link } from "react-router";
import { api, inbox, isColleague, type Agent, type Department, type InboxEntry, type Laufend, type Principal } from "../api";
import { MitRechner } from "./Rechner";
import Gesicht, { type Zustand } from "../components/Gesicht";
import Dauer from "../components/Dauer";
import { EntryCard } from "../pages/Inbox";

/* The team page — where everybody lands.
 *
 * It groups the agents by what they need from the reader: those waiting for a
 * decision, those at work, those at rest and those stopped. List and org chart
 * are pages of their own and are only linked.
 *
 * A waiting agent carries its open items as the inbox draws them (EntryCard),
 * so approving here is the same code as approving anywhere else.
 *
 * Everything comes from queries the shell makes anyway, plus the running
 * tasks. A landing page with its own queries would load the server at every
 * sign-in.
 */

/* How many open items are shown as cards; the rest is behind a link. */
const KARTEN = 12;

export default function Ueberblick({ me, einstellen }: { me: Principal; einstellen?: { to: string; title: string } }) {
  const { t } = useTranslation();
  const offen = useQuery({
    queryKey: ["inbox", "workspace-liste"],
    queryFn: () => inbox({ status: "open", sort: "urgent", limit: 100 }),
    refetchInterval: 30_000,
  });
  const agents = useQuery({
    queryKey: ["agents"],
    queryFn: () => api<Agent[] | null>("/agents"),
    staleTime: 60_000,
  });
  /* What is running, every ten seconds: the reason this page says something
     new after it has been opened. */
  const laufend = useQuery({
    queryKey: ["org-running"],
    queryFn: () => api<Laufend[] | null>("/org/running"),
    refetchInterval: 10_000,
  });

  /* The shell reads the departments too; the order is the server's. */
  const abteilungen = useQuery({
    queryKey: ["departments"],
    queryFn: () => api<Department[] | null>("/departments"),
    staleTime: 300_000,
  });

  const items = (offen.data?.items ?? []).slice(0, KARTEN);
  const alle = (agents.data ?? []).filter(isColleague);
  const laeuft = laufend.data ?? [];
  /* Waiting is read from every open item, not only from the ones shown as
     cards: an agent beyond the cut is still waiting. */
  const wartetBei = new Set((offen.data?.items ?? []).map((e) => e.agent_id));
  const laeuftBei = new Set(laeuft.map((l) => l.agent_id));
  const zustandVon = (id: string): Zustand => {
    const a = alle.find((x) => x.id === id);
    return a?.killed ? "killed" : wartetBei.has(id) ? "waiting" : "working";
  };

  /* One group per waiting agent, in the order of the most urgent item. */
  const wartende = new Map<string, InboxEntry[]>();
  for (const e of items) wartende.set(e.agent_id, [...(wartende.get(e.agent_id) ?? []), e]);
  const ohneKarte = alle.filter((a) => wartetBei.has(a.id) && !wartende.has(a.id));

  const uebrige = alle.filter((a) => !wartetBei.has(a.id) && !laeuftBei.has(a.id));
  /* Awake without a running task still counts as at work; the line under the
     name says that there is nothing to do. */
  const wach = uebrige.filter((a) => !a.killed && a.status !== "sleeping");
  const ruhend = uebrige.filter((a) => !a.killed && a.status === "sleeping");
  const gestoppt = uebrige.filter((a) => a.killed);

  /* Who rests stands by department (#898), whoever has none at the end.
     Waiting and working stay ungrouped: there the order is what needs
     somebody. */
  const bekannt = abteilungen.data ?? [];
  const ruhendNach = [
    ...bekannt.map((d) => ({ id: d.id, name: d.name, wer: ruhend.filter((a) => a.department_id === d.id) })),
    { id: "", name: t("team.ohneAbteilung"), wer: ruhend.filter((a) => !bekannt.some((d) => d.id === a.department_id)) },
  ].filter((g) => g.wer.length > 0);
  const gegliedert = ruhendNach.some((g) => g.id !== "");

  const kollege = (a: Agent, zustand: Zustand, zeile?: string) => (
    <Link key={a.id} to={`/team/${a.id}`} className="tm-peer">
      <MitRechner host={a.host}>
        <Gesicht schluessel={a.slug} zustand={zustand} groesse={64} />
      </MitRechner>
      <span className="tm-peer-text">
        <b>{a.display_name}</b>
        {zeile && <span className="tm-peer-zeile">{zeile}</span>}
      </span>
    </Link>
  );

  return (
    <div className="tm-ueberblick">
      <header className="tm-ueberblick-kopf">
        <div className="tm-titelzeile">
          <PlaceViews place="team" view="live" />
          {/* What the page says in one line stands beside its title, as the
              draft has it — not as a greeting on a line of its own. */}
          <p className="tm-stand">
            {items.length > 0
              ? t("team.wartetLead", { count: offen.data?.pending ?? items.length })
              : laeuft.length > 0
                ? t("team.ueberblickLaeuft", { count: laeuft.length })
                : wach.length > 0
                  ? t("team.ueberblickArbeiten", { count: wach.length })
                  : t("team.wartetNichts")}
          </p>
          {einstellen && (
            <Link to={einstellen.to} className="btn sm primary" title={einstellen.title}>
              {t("team.einstellen")}
            </Link>
          )}
        </div>
      </header>

      <>
          {(wartende.size > 0 || ohneKarte.length > 0) && (
            <section className="tm-band">
              <h2>{t("team.wartet")}</h2>
              {[...wartende].map(([id, offene]) => (
                <div key={id} className="tm-paar">
                  <Link to={`/team/${id}`} className="tm-peer hoch">
                    <Gesicht schluessel={offene[0].agent_slug} zustand={zustandVon(id)} groesse={76} />
                    <b>{offene[0].agent_name}</b>
                  </Link>
                  <div className="tm-paar-karten">
                    {offene.map((e) => (
                      <div key={`${e.type}-${e.id}`} className="tm-freigabe">
                        <EntryCard
                          entry={e}
                          me={me}
                          imGespraech
                          nach={
                            <Link to={`/team/${id}`} className="tm-freigabe-hin">
                              {t("team.gespraech")}
                            </Link>
                          }
                        />
                        {/* A question's card leads to the conversation itself;
                            an approval carries the link beside its buttons. */}
                        {e.type !== "question" && e.type !== "approval" && (
                          <Link to={`/team/${id}`} className="tm-freigabe-hin">
                            {t("team.gespraech")}
                          </Link>
                        )}
                      </div>
                    ))}
                  </div>
                </div>
              ))}
              {ohneKarte.map((a) => kollege(a, zustandVon(a.id)))}
              {(offen.data?.pending ?? 0) > items.length && (
                <Link to="/team" className="tm-wartet-alle">
                  {t("team.alleOffenen")}
                </Link>
              )}
            </section>
          )}

          {(laeuft.length > 0 || wach.length > 0) && (
            <section className="tm-band">
              <h2>{t("team.arbeitenJetzt")}</h2>
              {/* One entry per running task: the task, the last recorded step
                  and a duration that counts on in the browser. */}
              {laeuft.map((l) => (
                <Link key={l.task_id} to={`/team/${l.agent_id}`} className="tm-peer">
                  <Gesicht schluessel={l.agent_slug} zustand="working" groesse={64} />
                  <span className="tm-peer-text">
                    <b>{l.agent_name}</b>
                    <span className="tm-peer-zeile">{l.title}</span>
                    <span className="tm-peer-unten">
                      {l.step && <>{t(`team.schritt.${l.step}`, l.step)} · </>}
                      <Dauer seit={l.since} />
                    </span>
                  </span>
                </Link>
              ))}
              {wach.map((a) => kollege(a, "working", t("team.bereit")))}
            </section>
          )}

          {ruhend.length > 0 && (
            <section className="tm-band">
              <h2>{t("team.ruht")}</h2>
              {gegliedert
                ? ruhendNach.map((g) => (
                    <div key={g.id} className="tm-abteilung" role="group" aria-label={g.name}>
                      <h3>{g.name}</h3>
                      {g.wer.map((a) => kollege(a, "sleeping"))}
                    </div>
                  ))
                : ruhend.map((a) => kollege(a, "sleeping"))}
            </section>
          )}

          {gestoppt.length > 0 && (
            <section className="tm-band">
              <h2>{t("team.gestoppt")}</h2>
              {gestoppt.map((a) => kollege(a, "killed"))}
            </section>
          )}

          {!agents.isLoading && alle.length === 0 && <p className="tm-leise">{t("chat.noAgents")}</p>}
      </>
    </div>
  );
}
