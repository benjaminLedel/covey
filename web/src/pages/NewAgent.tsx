import { useRef, useState, type CSSProperties } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link, useNavigate } from "react-router";
import { useTranslation } from "react-i18next";
import {
  api,
  hireAgent,
  isDraft,
  openDirect,
  post,
  postConversationMessage,
  type Agent,
  type AgentTemplate,
  type Principal,
} from "../api";
import { BirdEditor, randomLook } from "../components/BirdEditor";
import { BirdMark } from "../components/BirdMark";
import Gesicht, { gefiederfarbe, vollerLook } from "../components/Gesicht";
import { Zeichen } from "../components/navicons";
import i18n from "../i18n";
import { atLevel, useLevel } from "../level";
import type { Look } from "../look";
import { usePersonal, useWorkspace } from "../personal";
import { rollAgentName, slugify } from "../names";
import { canSetUpTargets } from "./agent/roles";
import { TargetSetupWizard } from "./targets/SetupWizard";
import { AccessStep } from "../onboarding/AccessStep";
import { JobBrief, createDescribed } from "../onboarding/JobBrief";
import { Option } from "../onboarding/Option";
import "../onboarding.css";

/* A new colleague, in the manner of the first start (#889): what it is to do,
 * who it is, what it works with, the first task. The job in one's own words comes first, the
 * ready-made roles are the short cut under it (#894). The agent exists from the second page on, as a
 * draft; hiring it is the last button and says so.
 *
 * The other ways in — a brief for the People department, every field by hand,
 * a bundle — stand as links under the roles and open the dialog on the agents
 * page. */

const STEPS = ["role", "who", "access", "start"] as const;
const OWN = "own";
const PEOPLE = "people";
/* Reviews colleagues; a workspace has none (#948). */
const DOCTOR = "covey-doctor";

type Part = { agent?: { slug?: string; look?: Look } };
const part = (v?: AgentTemplate) => (v?.bundle as Part | undefined)?.agent;
const birdOf = (v: AgentTemplate) => part(v)?.slug || v.name;

export default function NewAgent({ me }: { me: Principal }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const navigate = useNavigate();
  const level = useLevel();
  const [at, setAt] = useState(0);
  const space = useWorkspace(me);
  const colleagues = useQuery({ queryKey: ["agents"], queryFn: () => api<Agent[] | null>("/agents"), enabled: !!me.Personal });
  const step = STEPS[at];

  const personal = usePersonal();
  const templates = useQuery({
    queryKey: ["templates", i18n.language],
    queryFn: () => api<AgentTemplate[] | null>(`/templates?lang=${encodeURIComponent(i18n.language)}`),
  });
  /* The People department comes into being through the setup (/setup/people). */
  const roles = (templates.data ?? []).filter((v) => birdOf(v) !== PEOPLE && !(personal && birdOf(v) === DOCTOR));
  const [pick, setPick] = useState(OWN);
  const [job, setJob] = useState("");

  const [name, setName] = useState("");
  const [slug, setSlug] = useState("");
  const [look, setLook] = useState<Look>(() => randomLook());
  /* The bird of the description, kept while a role with its own is chosen. */
  const [ownLook, setOwnLook] = useState<Look>(look);
  /* A name that arrives late must not overwrite one that was typed. */
  const typed = useRef(false);
  /* What the agent is for decides the bird (#901): the name is rolled when that
     is known, and again only when it changed. */
  const role = roles.find((v) => v.id === pick);
  const work = role ? `${role.name} ${role.description}` : job.trim();
  const rolledFor = useRef<string | null>(null);
  const roll = async () => {
    rolledFor.current = work;
    const g = await rollAgentName(work);
    if (typed.current) return;
    setName(g.name);
    setSlug(g.slug);
  };
  const toWho = () => {
    setAt(1);
    if (!typed.current && rolledFor.current !== work) roll().catch(() => {});
  };

  const [made, setMade] = useState<{ agent: Agent; warnings: string[] } | null>(null);
  const create = useMutation({
    mutationFn: async () => {
      const who = { slug: slug.trim(), display_name: name.trim(), look };
      if (pick !== OWN) return post<{ agent: Agent; warnings: string[] }>(`/templates/${pick}/instantiate`, who);
      const agent = await createDescribed(who, job);
      return { agent, warnings: [] };
    },
    onSuccess: (r) => {
      setMade({
        agent: r.agent,
        /* That it is a draft is what the page says anyway. */
        warnings: (r.warnings ?? []).filter((w) => !w.startsWith("the agent was created as a draft")),
      });
      setAt(2);
    },
    /* Also after a failure: the agent may exist without its text. */
    onSettled: () => void qc.invalidateQueries({ queryKey: ["agents"] }),
  });

  const agent = made?.agent;
  const [connecting, setConnecting] = useState<string | null>(null);
  const canSetUp = canSetUpTargets(me.Role);
  const page = agent ? (me.TeamSurface ? `/team/${agent.id}?panel=profil` : `/agents/${agent.id}`) : "/agents";
  const [task, setTask] = useState("");
  const start = useMutation({
    mutationFn: async () => {
      const a = agent!;
      const text = task.trim();
      if (isDraft(a)) await hireAgent(a.id);
      if (me.TeamSurface) {
        const c = await openDirect({ kind: "agent", id: a.id });
        await postConversationMessage(c.id, text);
        return `/team/${a.id}`;
      }
      await post(`/agents/${a.id}/tasks`, { title: text.split("\n")[0].slice(0, 120), body: text });
      return `/agents/${a.id}`;
    },
    onSuccess: (to) => {
      void qc.invalidateQueries({ queryKey: ["agents"] });
      void qc.invalidateQueries({ queryKey: ["agent"] });
      navigate(to);
    },
  });

  const choose = (id: string) => {
    if (id === pick) return;
    if (pick === OWN) setOwnLook(look);
    setPick(id);
    setLook(part(roles.find((v) => v.id === id))?.look ?? (pick === OWN ? look : ownLook));
  };
  const busy = create.isPending || start.isPending;
  const error = step === "who" ? create.error : step === "start" ? start.error : null;
  const primary = {
    role: { label: t("setup.next"), off: pick === OWN && !job.trim(), run: toWho },
    who: {
      label: create.isPending ? t("setup.people.creating") : t("setup.agent.next"),
      off: !name.trim() || !slug.trim(),
      run: () => create.mutate(),
    },
    access: { label: t("setup.next"), off: false, run: () => setAt(3) },
    start: { label: t("setup.task.hireGo"), off: !task.trim(), run: () => start.mutate() },
  }[step];
  const position = t("setup.step", {
    n: at + 1,
    total: STEPS.length,
    name: t(step === "role" ? "newAgent.stepRole" : step === "who" ? "newAgent.stepWho" : step === "access" ? "newAgent.stepAccess" : "newAgent.stepStart"),
  });
  const described = pick === OWN ? look : ownLook;
  const ideas = [t("setup.task.other1"), t("setup.task.other2")];

  /* Said before the form rather than after it. */
  if (!agent && space.data && colleagues.data && colleagues.data.length >= space.data.max_agents) {
    return (
      <div className="ob">
        <main className="ob-form">
          <div className="ob-body">
            <h1>{t("personal.full", { count: space.data.max_agents })}</h1>
            <p>{t("personal.fullText")}</p>
            <div>
              <Link className="btn primary" to="/agents">
                {t("personal.toAgents")}
              </Link>
            </div>
          </div>
        </main>
      </div>
    );
  }

  return (
    <div className="ob">
      <header className="ob-top">
        <span className="ob-brand">
          <BirdMark size={26} />
          covey
        </span>
        <span className="ob-dots" role="img" aria-label={position}>
          {STEPS.map((s, i) => (
            <i key={s} className={i < at ? "done" : i === at ? "now" : ""} />
          ))}
        </span>
        <Link className="btn sm" to={page}>
          {agent ? t("newAgent.draft") : t("modal.cancel")}
        </Link>
      </header>

      <form
        className="ob-form"
        onSubmit={(e) => {
          e.preventDefault();
          if (!primary.off && !busy) primary.run();
        }}
      >
        <main className="ob-body" key={step}>
          {step === "role" && (
            <>
              <h1>{t("newAgent.title")}</h1>
              <p>{t("newAgent.lead")}</p>
              <JobBrief
                on={pick === OWN}
                look={described}
                job={job}
                autoFocus
                onFocus={() => choose(OWN)}
                onChange={(v) => {
                  choose(OWN);
                  setJob(v);
                }}
              />
              {roles.length > 0 && <p className="ob-sub">{t("newAgent.ready")}</p>}
              <div className="ob-grid">
                {roles.map((v) => (
                  <Option
                    key={v.id}
                    on={pick === v.id}
                    title={v.name}
                    text={v.description}
                    bird={
                      <Gesicht
                        schluessel={birdOf(v)}
                        look={part(v)?.look}
                        zustand={pick === v.id ? "working" : "sleeping"}
                        groesse={46}
                      />
                    }
                    onClick={() => choose(v.id)}
                  />
                ))}
              </div>
              <div className="na-more">
                {!me.Personal && <Link to="/agents?create=brief">{t("dashboard.pathBrief")}</Link>}
                {!me.Personal && <Link to="/agents?create=manual">{t("dashboard.manualCreate")}</Link>}
                <Link to="/agents?create=import">{t("newAgent.file")}</Link>
              </div>
            </>
          )}

          {step === "who" && (
            <>
              <h1>{t("newAgent.who")}</h1>
              <div
                className="na-stage"
                style={{ "--feder": gefiederfarbe(vollerLook(slug, look).plumage) } as CSSProperties}
              >
                <Gesicht schluessel={slug} look={look} zustand="waiting" groesse={148} />
                <BirdEditor slug={slug} look={look} onChange={setLook} />
                <button type="button" className="btn sm" onClick={() => setLook(randomLook(look))}>
                  {t("bird.shuffle")}
                </button>
              </div>
              <div>
                <label htmlFor="na-name">{t("newAgent.name")}</label>
                <div className="na-name">
                  <input
                    id="na-name"
                    value={name}
                    autoComplete="off"
                    onChange={(e) => {
                      typed.current = true;
                      setName(e.target.value);
                      setSlug(slugify(e.target.value));
                    }}
                  />
                  <button
                    type="button"
                    className="btn"
                    title={t("dashboard.rollDice")}
                    aria-label={t("dashboard.rollDice")}
                    onClick={() => {
                      typed.current = false;
                      roll().catch(() => {});
                    }}
                  >
                    <Zeichen name="dice" />
                  </button>
                </div>
              </div>
              {(atLevel(level, "tech") || create.isError) && (
                <div>
                  <label htmlFor="na-slug">{t("dashboard.slug")}</label>
                  <input id="na-slug" className="mono" value={slug} onChange={(e) => setSlug(e.target.value)} />
                </div>
              )}
              <p className="ob-hint">{t("newAgent.whoLead")}</p>
            </>
          )}

          {step === "access" && agent && (
            <AccessStep agent={agent} canSetUp={canSetUp} onConnect={setConnecting}>
              {made!.warnings.length > 0 && (
                <>
                  <p className="ob-sub">{t("newAgent.missing")}</p>
                  <ul className="na-missing">
                    {made!.warnings.map((w) => (
                      <li key={w}>{w}</li>
                    ))}
                  </ul>
                </>
              )}
            </AccessStep>
          )}

          {step === "start" && agent && (
            <>
              <h1>{t("setup.task.ready", { agent: agent.display_name })}</h1>
              <div className="na-stage" style={{ "--feder": gefiederfarbe(vollerLook(agent.slug, look).plumage) } as CSSProperties}>
                <Gesicht schluessel={agent.slug} look={look} zustand="waiting" groesse={120} />
              </div>
              <p className="ob-sub">{t("setup.task.question")}</p>
              <div className="ob-opts">
                {ideas.map((x) => (
                  <Option key={x} on={task === x} title={x} onClick={() => setTask(x)} />
                ))}
              </div>
              <textarea
                rows={3}
                value={task}
                aria-label={t("setup.task.own")}
                placeholder={t("setup.task.own")}
                onChange={(e) => setTask(e.target.value)}
              />
              <p className="ob-hint">{t("setup.task.draft", { agent: agent.display_name })}</p>
            </>
          )}
          {error && (
            <p className="pub-error" role="alert">
              {(error as Error).message}
            </p>
          )}
        </main>

        <footer className="ob-foot">
          <span className="ob-pos">{position}</span>
          {(step === "who" || step === "start") && (
            <button type="button" className="btn" disabled={busy} onClick={() => setAt(at - 1)}>
              {t("setup.back")}
            </button>
          )}
          <button className="btn primary" disabled={primary.off || busy}>
            {primary.label}
          </button>
        </footer>
      </form>
      {connecting && agent && (
        <TargetSetupWizard
          name={connecting}
          agent={agent.id}
          mayAssign={canSetUp}
          onClose={() => {
            setConnecting(null);
            void qc.invalidateQueries({ queryKey: ["agent-systems", agent.id] });
          }}
        />
      )}
    </div>
  );
}
