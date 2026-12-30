import { useLooks } from "../look";
import { Fragment, useEffect, useLayoutEffect, useMemo, useRef, useState, type CSSProperties } from "react";
import AnsEnde from "./AnsEnde";
import { useAmEnde } from "./amEnde";
import { ErwaehnungsListe, useErwaehnung, type Kandidat } from "./Erwaehnung";
import { useInfiniteQuery, useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link, useNavigate } from "react-router";
import {
  addConversationMember,
  api,
  conversationMessages,
  markConversationRead,
  photoUrl,
  postConversationMessage,
  removeConversationMember,
  renameConversation,
  setConversationMuted,
  type Conversation,
  type ConversationMember,
  type ConversationMessage,
  type OrgChart,
  type Principal,
} from "../api";
import { gespraechName } from "./conversationName";
import { Markdown } from "../components/Markdown";
import { chatVoice, levelText } from "../pages/voices/occasions";
import { Avatar } from "../components/person";
import { federfarbe } from "../components/Gesicht";
import { NavIcon } from "../components/navicons";
import Kopf, { Stapel } from "./Kopf";
import Vorschlag from "./Vorschlag";
import Attachments, { attachmentLimit } from "./Attachments";
import { AngabenDialog } from "./Angaben";
import { KontoDialog } from "./Konten";
import { hinweiseAus, NichtMehrMelden } from "./Hinweise";
import { Refused } from "../components/Refused";
import { ReportButton, ReportDialog, useBlocks, type ReportTarget } from "./Melden";

/* A conversation with members (#440): a group, or a direct conversation
 * between two people. The direct conversation with an agent keeps its own
 * view (Thread.tsx), because it carries the agent's work around it — what
 * is running, the reply at a parked question, the reactions. Here it is
 * people talking, and agents where somebody addresses them.
 *
 * What the reader sees is the conversation and nothing else: the messages of
 * its members, and what a task opened here reported back. */

const uhr = (iso: string, lang: string) =>
  new Date(iso).toLocaleTimeString(lang, { hour: "2-digit", minute: "2-digit" });
const tag = (iso: string) => new Date(iso).toDateString();

export default function Gespraech({ id, me }: { id: string; me: Principal }) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const navigate = useNavigate();
  const [text, setText] = useState("");
  const [antwortAuf, setAntwortAuf] = useState<ConversationMessage | null>(null);
  // A question for the reader's own details (#962).
  const [konto, setKonto] = useState<ConversationMessage | null>(null);
  const [angaben, setAngaben] = useState<ConversationMessage | null>(null);
  const [gemeldet, setGemeldet] = useState<ReportTarget | null>(null);
  const sperren = useBlocks();
  /* Files for the next message (#586). */
  const [dateien, setDateien] = useState<File[]>([]);
  const dateiwahl = useRef<HTMLInputElement>(null);
  const [mitgliederOffen, setMitgliederOffen] = useState(false);
  const verlaufRef = useRef<HTMLDivElement>(null);
  const inhaltRef = useRef<HTMLDivElement>(null);
  const { weg, ansEnde } = useAmEnde(verlaufRef, inhaltRef);
  const [umbenennen, setUmbenennen] = useState(false);
  const [neuerTitel, setNeuerTitel] = useState("");

  const conv = useQuery({
    queryKey: ["conversation", id, "kopf"],
    queryFn: () => api<Conversation>(`/conversations/${id}`),
  });
  /* Pages backwards: the first page is the newest, "older" adds the one
     before it. The event stream (App.tsx) invalidates, the half minute is
     the net under it. */
  const seiten = useInfiniteQuery({
    queryKey: ["conversation", id, "nachrichten"],
    queryFn: ({ pageParam }) => conversationMessages(id, pageParam),
    initialPageParam: undefined as ConversationMessage | undefined,
    getNextPageParam: (letzte) => (letzte.more ? letzte.messages[0] : undefined),
    refetchInterval: 30_000,
  });
  const nachrichten = useMemo(
    () => [...(seiten.data?.pages ?? [])].reverse().flatMap((p) => p.messages),
    [seiten.data],
  );
  const pending = seiten.data?.pages[0]?.pending ?? false;
  /* Whether messages here get a quick reply at all (#483): without model
     access in the control plane every one becomes a task, and the thread
     says so rather than leaving the wait unexplained. */
  const triage = useQuery({
    queryKey: ["org-triage"],
    queryFn: () => api<{ mode: string; available: boolean }>("/org/chat-triage"),
    staleTime: 300_000,
  });

  const neueste = nachrichten.length > 0 ? nachrichten[nachrichten.length - 1].created_at : "";
  useEffect(() => {
    if (!neueste) return;
    markConversationRead(id, neueste)
      .then(() => qc.invalidateQueries({ queryKey: ["conversations"] }))
      .catch(() => {});
  }, [id, neueste, qc]);
  /* An older page goes in above what is being read: the same distance to the
     end is the same place. */
  const vorAelteren = useRef<number | null>(null);
  const seitenzahl = seiten.data?.pages.length ?? 0;
  const aeltere = () => {
    const el = verlaufRef.current;
    vorAelteren.current = el ? el.scrollHeight - el.scrollTop : null;
    void seiten.fetchNextPage();
  };
  useLayoutEffect(() => {
    const el = verlaufRef.current;
    if (el && vorAelteren.current !== null) el.scrollTop = el.scrollHeight - vorAelteren.current;
    vorAelteren.current = null;
  }, [seitenzahl]);

  const c = conv.data;
  const aktive = (c?.members ?? []).filter((m) => !m.left_at);
  const ich = aktive.find((m) => m.kind === "human" && m.id === me.ID);
  const gruppe = c?.kind === "group";
  const wer = (m: ConversationMessage) => aktive.find((x) => x.kind === m.author_kind && x.id === m.author_id);
  const anderer = aktive.find((m) => !(m.kind === "human" && m.id === me.ID));
  /* The other person's function and photo come from the org chart the shell
     keeps warm; a conversation carries only names. */
  const chart = useQuery({ queryKey: ["org-chart"], queryFn: () => api<OrgChart>("/org/chart"), staleTime: 300_000 });
  const andererMensch = anderer?.kind === "human" ? chart.data?.humans.find((h) => h.id === anderer.id) : undefined;
  /* The other person of a direct conversation is blocked (#1033): nothing is
     written here until that is taken back. */
  const gesperrt = !gruppe && anderer?.kind === "human" && sperren.has(anderer.id);
  const andererFoto = andererMensch ? photoUrl(andererMensch.id, andererMensch.photo_id) : undefined;
  const taufen = useMutation({
    mutationFn: (titel: string) => renameConversation(id, titel),
    onSuccess: () => {
      setUmbenennen(false);
      qc.invalidateQueries({ queryKey: ["conversation", id] });
      qc.invalidateQueries({ queryKey: ["conversations"] });
    },
  });
  const vonMir = (m: ConversationMessage) => m.author_kind === "human" && m.author_id === me.ID;

  /* The conversation is tinted by its agent's plumage, where exactly one
     agent is in it. */
  useLooks();
  const agenten = aktive.filter((m) => m.kind === "agent");
  const feder = agenten.length === 1 && agenten[0].slug ? federfarbe(agenten[0].slug) : undefined;
  /* The photo at a person's message, from the org chart. */
  const foto = (m: ConversationMessage) => {
    const h = m.author_kind === "human" ? chart.data?.humans?.find((x) => x.id === m.author_id) : undefined;
    return h ? photoUrl(h.id, h.photo_id) : undefined;
  };

  /* "@" in a group: the other members, agents first — they are the ones a
     mention wakes. A person is addressed by first name. */
  const feld = useRef<HTMLTextAreaElement>(null);
  const kandidaten: Kandidat[] = gruppe
    ? aktive
        .filter((m) => !(m.kind === "human" && m.id === me.ID))
        .sort((a, b) => (a.kind === b.kind ? 0 : a.kind === "agent" ? -1 : 1))
        .map((m) => ({
          key: `${m.kind}:${m.id}`,
          name: m.name,
          handle: m.kind === "agent" ? m.slug || m.name.split(" ")[0] : m.name.split(" ")[0],
          human: m.kind === "human",
          slug: m.slug,
        }))
    : [];
  const erw = useErwaehnung({ text, setText, feld, kandidaten });

  const senden = useMutation({
    mutationFn: () => postConversationMessage(id, text.trim(), antwortAuf?.id, dateien),
    onSuccess: () => {
      ansEnde();
      setText("");
      setAntwortAuf(null);
      setDateien([]);
    },
    onSettled: () => {
      qc.invalidateQueries({ queryKey: ["conversation", id] });
      qc.invalidateQueries({ queryKey: ["conversations"] });
    },
  });
  const stumm = useMutation({
    mutationFn: (muted: boolean) => setConversationMuted(id, muted),
    onSettled: () => {
      qc.invalidateQueries({ queryKey: ["conversation", id] });
      qc.invalidateQueries({ queryKey: ["conversations"] });
    },
  });
  const gehen = useMutation({
    mutationFn: () => removeConversationMember(id, { kind: "human", id: me.ID }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["conversations"] });
      navigate("/team");
    },
  });

  /* The server's limits, said before the upload rather than after it. */
  const grenze = attachmentLimit(t, dateien);
  const abschicken = () => {
    if ((text.trim() || dateien.length > 0) && !grenze && !senden.isPending) senden.mutate();
  };

  return (
    <div className="tm-thread" style={feder ? ({ "--feder": feder } as CSSProperties) : undefined}>
      <Kopf
        verlauf={verlaufRef}
        zeichen={
          !c ? null : gruppe ? (
            <button
              className="tm-stapel-knopf"
              onClick={() => setMitgliederOffen((v) => !v)}
              aria-label={t("conversation.members")}
              aria-expanded={mitgliederOffen}
            >
              <Stapel zahl={aktive.length}>
                {aktive.slice(0, 3).map((m) => (
                  <Avatar key={`${m.kind}:${m.id}`} name={m.name} human={m.kind === "human"} slug={m.slug} size={28} />
                ))}
              </Stapel>
            </button>
          ) : anderer ? (
            <Avatar name={anderer.name} human={anderer.kind === "human"} slug={anderer.slug} photo={andererFoto} size={46} />
          ) : null
        }
        titel={
          umbenennen ? (
            <form
              onSubmit={(e) => {
                e.preventDefault();
                if (neuerTitel.trim()) taufen.mutate(neuerTitel.trim());
              }}
            >
              <input
                className="tm-titel-feld"
                autoFocus
                value={neuerTitel}
                maxLength={120}
                onChange={(e) => setNeuerTitel(e.target.value)}
                onBlur={() => setUmbenennen(false)}
                onKeyDown={(e) => e.key === "Escape" && setUmbenennen(false)}
                aria-label={t("conversation.groupTitle")}
              />
            </form>
          ) : c ? (
            gespraechName(c, me.ID)
          ) : (
            "…"
          )
        }
        zeile={
          c &&
          (gruppe ? (
            <span>{t("conversation.membersCount", { count: aktive.length })}</span>
          ) : (
            (andererMensch?.job_title || anderer?.email) && <span>{andererMensch?.job_title || anderer?.email}</span>
          ))
        }
        aktionen={
          gruppe
            ? [{ icon: "user", label: t("conversation.members"), an: mitgliederOffen, onClick: () => setMitgliederOffen((v) => !v) }]
            : []
        }
        menue={[
          ...(!gruppe && anderer?.kind === "human" ? [{ icon: "user", label: t("conversation.profile"), to: `/people/${anderer.id}` }] : []),
          ...(gruppe && ich?.role === "owner"
            ? [{ icon: "note", label: t("conversation.rename"), onClick: () => { setNeuerTitel(c?.title ?? ""); setUmbenennen(true); } }]
            : []),
          {
            icon: "bell",
            label: ich?.muted ? t("conversation.unmute") : t("conversation.mute"),
            an: !!ich?.muted,
            onClick: () => stumm.mutate(!ich?.muted),
          },
          ...(!gruppe && anderer?.kind === "human"
            ? [{
                icon: "block",
                label: t(gesperrt ? "report.unblock" : "report.block"),
                danger: !gesperrt,
                onClick: () => sperren.change.mutate({ id: anderer.id, on: !gesperrt }),
              }]
            : []),
          ...(gruppe ? [{ icon: "logout", label: t("conversation.leave"), danger: true, onClick: () => gehen.mutate() }] : []),
        ]}
        unter={gruppe && mitgliederOffen && c ? <Mitglieder conv={c} me={me} /> : null}
      />

      <Refused<unknown> of={[taufen, stumm, gehen, sperren.change]} className="tm-fehler" />

      <div className="tm-verlauf" ref={verlaufRef}>
        <div className="tm-verlauf-inhalt" ref={inhaltRef}>
        {seiten.hasNextPage && (
          <button className="btn sm tm-aelter" onClick={aeltere} disabled={seiten.isFetchingNextPage}>
            {t("conversation.older")}
          </button>
        )}
        {seiten.isLoading && <p className="tm-leise">{t("common.loading")}</p>}
        {!seiten.isLoading && nachrichten.length === 0 && (
          <div className="tm-leer">
            <p>{t("conversation.emptyThread")}</p>
            {gruppe && aktive.some((m) => m.kind === "agent") && <p className="tm-leise">{t("conversation.agentHint")}</p>}
          </div>
        )}
        {nachrichten.map((m, i) => {
          const vorige = i > 0 ? nachrichten[i - 1] : null;
          const folgt =
            !!vorige &&
            vorige.author_kind === m.author_kind &&
            vorige.author_id === m.author_id &&
            tag(vorige.created_at) === tag(m.created_at) &&
            Date.parse(m.created_at) - Date.parse(vorige.created_at) < 5 * 60_000 &&
            m.kind === "text";
          const neuerTag = i === 0 || tag(nachrichten[i - 1].created_at) !== tag(m.created_at);
          const autor = wer(m);
          const bezug = m.reply_to ? nachrichten.find((x) => x.id === m.reply_to) : undefined;
          return (
            <Fragment key={m.id}>
              {neuerTag && <div className="tm-tag">{new Date(m.created_at).toLocaleDateString(i18n.language)}</div>}
              <article className={`tm-blase ${vonMir(m) ? "ich" : "er"} k-${m.kind === "text" ? "message" : m.kind}${folgt ? " folgt" : ""}`}>
                <span className="tm-blase-wer" aria-hidden="true">
                  {!folgt && (
                    <Avatar name={m.author_name || "?"} human={m.author_kind === "human"} slug={autor?.slug} photo={foto(m)} size={36} />
                  )}
                </span>
                <div className="tm-blase-inhalt">
                  {!folgt && (
                    <div className="tm-blase-kopf">
                      <span className="tm-blase-name">{m.author_name}</span>
                      {(m.kind === "question" || m.kind === "error") && (
                        <span className={`tm-blase-art a-${m.kind}`}>{t(`chat.kind.${m.kind}`)}</span>
                      )}
                      {m.author_kind === "agent" && <StimmeHinweis meta={m.meta} />}
                      <time dateTime={m.created_at}>{uhr(m.created_at, i18n.language)}</time>
                    </div>
                  )}
                  {bezug && (
                    <p className="tm-bezug">
                      {t("conversation.replyingTo", { name: bezug.author_name || "" })}: {bezug.text.slice(0, 80)}
                    </p>
                  )}
                  {m.blocked && (
                    <p className="tm-leise tm-verborgen">
                      {t("report.hidden")}{" "}
                      <button className="linkish" onClick={() => sperren.change.mutate({ id: m.author_id!, on: false })}>
                        {t("report.unblock")}
                      </button>
                    </p>
                  )}
                  {m.kind === "config_proposal" && m.proposal ? (
                    <Vorschlag card={m.proposal} />
                  ) : m.text ? (
                    <div className="tm-blase-text">
                      <Markdown text={m.text} />
                    </div>
                  ) : null}
                  <Attachments files={m.attachments} />
                  {m.report && m.report !== m.text && (
                    <details className="tm-bericht">
                      <summary>{t("chat.bericht")}</summary>
                      <div className="tm-blase-text">
                        <Markdown text={m.report} />
                      </div>
                    </details>
                  )}
                  {m.kind === "question" && m.task_id && m.task_state === "blocked" && m.meta?.details && m.meta.details_for === me.ID && (
                    <button className="btn primary sm" onClick={() => setAngaben(m)}>
                      {t("details.enter")}
                    </button>
                  )}
                  {m.kind === "question" && m.task_id && m.task_state === "blocked" && m.author_id && m.meta?.connect && m.meta.connect_for === me.ID && (
                    <button className="btn primary sm" onClick={() => setKonto(m)}>
                      {t("connect.button")}
                    </button>
                  )}
                  {!gruppe && m.author_id && hinweiseAus(m.meta).length > 0 && (
                    <NichtMehrMelden agentId={m.author_id} name={m.author_name ?? ""} liste={hinweiseAus(m.meta)} />
                  )}
                  {gruppe && m.author_kind === "agent" && (
                    <button className="tm-antworten" onClick={() => setAntwortAuf(m)}>
                      {t("conversation.reply")}
                    </button>
                  )}
                </div>
                {!vonMir(m) && !m.blocked && m.author_kind !== "system" && (
                  <ReportButton
                    onClick={() =>
                      setGemeldet({ conversation: id, message: m.id, name: m.author_name ?? "", human: m.author_kind === "human" })
                    }
                  />
                )}
              </article>
            </Fragment>
          );
        })}
        {pending && (
          <article className="tm-blase er tm-tippt">
            <span className="tm-blase-wer" aria-hidden="true" />
            <div className="tm-blase-inhalt">
              <div className="tm-tippt-blase" aria-label={t("team.arbeitetGerade")}>
                <span /> <span /> <span />
              </div>
            </div>
          </article>
        )}
        </div>
        <AnsEnde zeigen={weg} onClick={ansEnde} />
      </div>

      <div className="tm-eingabe">
        {triage.data && !triage.data.available && aktive.some((m) => m.kind === "agent") && (
          <p className="tm-leise tm-ohne-triage">
            {t("conversation.noTriage")}{" "}
            {me.Role === "org_admin" ? (
              <>
                {t("conversation.noTriageFix")} <Link to="/secrets">{t("nav.secrets")}</Link> ·{" "}
                <Link to="/infrastructure">{t("place.machines")}</Link>
              </>
            ) : (
              t("conversation.noTriageAsk")
            )}
          </p>
        )}
        {dateien.length > 0 && (
          <div className="tm-anhaenge">
            {dateien.map((f, i) => (
              <span key={`${f.name}-${i}`} className="tm-anhang">
                <NavIcon name="clip" />
                <span className="tm-anhang-name">{f.name}</span>
                <button
                  onClick={() => setDateien((a) => a.filter((_, j) => j !== i))}
                  aria-label={t("team.anhangEntfernen", { name: f.name })}
                  title={t("team.anhangEntfernen", { name: f.name })}
                >
                  ×
                </button>
              </span>
            ))}
          </div>
        )}
        {antwortAuf && (
          <div className="tm-anhaenge">
            <span className="tm-anhang">
              <span className="tm-anhang-name">{t("conversation.replyingTo", { name: antwortAuf.author_name || "" })}</span>
              <button onClick={() => setAntwortAuf(null)} aria-label={t("team.abbrechen")} title={t("team.abbrechen")}>
                ×
              </button>
            </span>
          </div>
        )}
        {gesperrt ? (
          <p className="tm-leise tm-gesperrt">
            {t("report.blockedHere", { name: anderer!.name })}{" "}
            <button className="linkish" onClick={() => sperren.change.mutate({ id: anderer!.id, on: false })}>
              {t("report.unblock")}
            </button>
          </p>
        ) : (
        <div className="tm-eingabe-reihe">
          <ErwaehnungsListe e={erw} id={`tm-erw-${id}`} />
          <input
            ref={dateiwahl}
            type="file"
            multiple
            hidden
            onChange={(ev) => {
              // Taken off the input before it is cleared (#652): the updater
              // may run after that, and would add an empty list.
              const gewaehlt = Array.from(ev.target.files ?? []);
              setDateien((a) => [...a, ...gewaehlt]);
              ev.target.value = "";
            }}
          />
          <button
            className="tm-eingabe-knopf"
            onClick={() => dateiwahl.current?.click()}
            title={t("team.anhaengen")}
            aria-label={t("team.anhaengen")}
          >
            <NavIcon name="clip" />
          </button>
          <textarea
            ref={feld}
            rows={1}
            value={text}
            onChange={(ev) => {
              setText(ev.target.value);
              erw.merke();
            }}
            onSelect={erw.merke}
            onClick={erw.merke}
            aria-autocomplete="list"
            aria-controls={erw.sichtbar ? `tm-erw-${id}` : undefined}
            aria-activedescendant={erw.sichtbar ? `tm-erw-${id}-${erw.index}` : undefined}
            onKeyDown={(ev) => {
              if (erw.taste(ev)) return;
              if (ev.key === "Enter" && !ev.shiftKey) {
                ev.preventDefault();
                abschicken();
              }
            }}
            placeholder={gruppe && aktive.some((x) => x.kind === "agent") ? t("conversation.placeholderGroup") : t("conversation.placeholder")}
            aria-label={t("conversation.placeholder")}
          />
          <button
            className="tm-eingabe-senden"
            onClick={abschicken}
            disabled={(!text.trim() && dateien.length === 0) || !!grenze || senden.isPending}
            title={t("chat.send")}
            aria-label={t("chat.send")}
          >
            <NavIcon name="arrowUp" />
          </button>
        </div>
        )}
      </div>
      {grenze && <p className="tm-fehler">{grenze}</p>}
      {senden.isError && <p className="tm-fehler">{String((senden.error as Error)?.message ?? senden.error)}</p>}
      {gemeldet && <ReportDialog target={gemeldet} me={me} onClose={() => setGemeldet(null)} />}
      {konto && (
        <KontoDialog provider={konto.meta!.connect} agent={{ id: konto.author_id!, name: konto.author_name ?? "" }} onClose={() => setKonto(null)} />
      )}
      {angaben && (
        <AngabenDialog
          agentId={angaben.author_id ?? ""}
          name={angaben.author_name ?? ""}
          taskId={angaben.task_id!}
          wish={angaben.meta!.details}
          onClose={() => setAngaben(null)}
        />
      )}
    </div>
  );
}

/* The members of a group: who is in it, and the one way to take somebody in
   — from the org chart, people and colleagues alike. */
function Mitglieder({ conv, me }: { conv: Conversation; me: Principal }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [wahl, setWahl] = useState("");
  const chart = useQuery({ queryKey: ["org-chart"], queryFn: () => api<OrgChart>("/org/chart") });
  const aktive = conv.members.filter((m) => !m.left_at);
  const drin = (kind: string, id: string) => aktive.some((m) => m.kind === kind && m.id === id);
  const binOwner = aktive.some((m) => m.kind === "human" && m.id === me.ID && m.role === "owner");
  const neu = useMutation({
    mutationFn: (v: string) => {
      const [kind, id] = v.split(":");
      return addConversationMember(conv.id, { kind: kind as "human" | "agent", id });
    },
    onSuccess: () => {
      setWahl("");
      qc.invalidateQueries({ queryKey: ["conversation", conv.id] });
    },
  });
  const raus = useMutation({
    mutationFn: (m: ConversationMember) => removeConversationMember(conv.id, { kind: m.kind, id: m.id }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["conversation", conv.id] }),
  });
  const kandidaten = [
    ...(chart.data?.humans ?? []).filter((h) => !drin("human", h.id)).map((h) => ({ v: `human:${h.id}`, name: h.display_name })),
    ...(chart.data?.agents ?? []).filter((a) => a.hired_at && !drin("agent", a.id)).map((a) => ({ v: `agent:${a.id}`, name: a.display_name })),
  ];
  return (
    <section className="tm-vorgaenge-flaeche tm-mitglieder" aria-label={t("conversation.members")}>
      <ul>
        {aktive.map((m) => (
          <li key={`${m.kind}:${m.id}`} className="tm-mitglied">
            <Avatar name={m.name} human={m.kind === "human"} slug={m.slug} size={22} />
            <span className="tm-mitglied-name">{m.name}</span>
            {m.role === "owner" && <span className="tm-leise">{t("conversation.owner")}</span>}
            {binOwner && !(m.kind === "human" && m.id === me.ID) && (
              <button className="btn sm" onClick={() => raus.mutate(m)}>
                {t("conversation.remove")}
              </button>
            )}
          </li>
        ))}
      </ul>
      <div className="flex gap-2 items-center" style={{ marginTop: 8 }}>
        <select value={wahl} onChange={(e) => setWahl(e.target.value)} aria-label={t("conversation.addMember")}>
          <option value="">{t("conversation.addMember")}</option>
          {kandidaten.map((k) => (
            <option key={k.v} value={k.v}>
              {k.name}
            </option>
          ))}
        </select>
        <button className="btn sm" disabled={!wahl || neu.isPending} onClick={() => neu.mutate(wahl)}>
          {t("conversation.add")}
        </button>
      </div>
      {(neu.isError || raus.isError) && <p className="tm-fehler">{String(neu.error ?? raus.error)}</p>}
    </section>
  );
}

/* The voice an agent's answer spoke in, and for whom (#471): a small label in
   the message head, the reason behind it on hover. Nothing when the message
   names no voice. */
function StimmeHinweis({ meta }: { meta?: Record<string, string> }) {
  const { t } = useTranslation();
  const v = chatVoice(meta);
  if (!v) return null;
  const why = v.level ? levelText(t, { level: v.level, reason: meta?.voice_reason ?? "" }) : "";
  return (
    <span className="tm-blase-stimme" title={why || undefined}>
      {v.audience ? t("voices.occ.chatVoiceFor", { voice: v.voice, audience: v.audience }) : t("voices.occ.chatVoice", { voice: v.voice })}
    </span>
  );
}
