import { useEffect, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link, useNavigate } from "react-router";
import { useTranslation } from "react-i18next";
import {
  api,
  hireAgent,
  isDraft,
  openDirect,
  patch,
  post,
  postConversationMessage,
  type Agent,
  type AgentTemplate,
  type Principal,
  type RuntimeInfo,
  type SetupState,
} from "../api";
import { randomLook } from "../components/BirdEditor";
import { BirdMark } from "../components/BirdMark";
import Gesicht from "../components/Gesicht";
import i18n from "../i18n";
import { LEVELS, getLevel, levelChosen, setLevel, type Level } from "../level";
import type { Look } from "../look";
import { rollAgentName } from "../names";
import { canSetUpTargets } from "./agent/roles";
import { TargetSetupWizard } from "./targets/SetupWizard";
import { AccessStep } from "../onboarding/AccessStep";
import { maySetUp } from "../onboarding/maySetUp";
import { JobBrief, createDescribed } from "../onboarding/JobBrief";
import { Option } from "../onboarding/Option";
import "../onboarding.css";
import { Refused } from "../components/Refused";

/* The onboarding: one question per page, in the order the product needs the
 * answers (spec/20).
 *
 *   you     the name and how much somebody wants to see — everybody
 *   model   the engine and its credential; checked before it is stored
 *   org     what this organisation does
 *   agent   the first colleague: described in one's own words (#906), the People
 *           department, or one from a template
 *   access  the systems that colleague works with, and where it runs (#917);
 *           only where there is a colleague that needs any
 *   task    a first message to that colleague, ending in the conversation
 *
 * The credential comes before the agent, not after it as in the draft: with
 * it the People department is written for this company, without it she comes
 * from the base bundle. Every step after the first can be skipped, because
 * everything here also goes by hand — the secrets and runtime pages, the
 * template library, the creation form. What the flow buys is the order.
 *
 * Whoever may not set an organisation up (the setup routes answer the manage
 * roles only) gets the first step and nothing else. */

type StepId = "you" | "model" | "org" | "agent" | "access" | "task";
const ALL: StepId[] = ["you", "model", "org", "agent", "access", "task"];
const PEOPLE = "people";
const OWN = "own";

const fehler = (e: unknown) => String((e as Error)?.message ?? e);

/* The chosen colleague introduces itself under the cards; with a long list of
   templates that is below the fold, so it is brought into view. */
const zeigen = (el: HTMLElement | null) => el?.scrollIntoView?.({ block: "nearest", behavior: "smooth" });

export default function Setup({ me }: { me: Principal }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const navigate = useNavigate();
  const manage = maySetUp(me);
  const state = useQuery({
    queryKey: ["setup"],
    queryFn: () => api<SetupState>("/setup/state"),
    enabled: manage,
    retry: false,
  });
  const refresh = () => qc.invalidateQueries({ queryKey: ["setup"] });
  const st = state.data;

  /* Where somebody comes in: at the first question on a first visit, at the
     first open one when they return. Decided once, when the state is there —
     a step that ticks itself off must not move the page under the person. */
  const [at, setAt] = useState<number | null>(manage ? null : 0);
  useEffect(() => {
    if (at !== null || !st) return;
    const open = !st.engine_done ? 1 : !st.org_done ? 2 : !st.people_done ? 3 : 0;
    setAt(levelChosen() ? open : 0);
  }, [at, st]);

  // --- you ---------------------------------------------------------------
  const [name, setName] = useState(me.DisplayName ?? "");
  const [level, setLevelChoice] = useState<Level>(getLevel());
  /* The level is kept the moment the step is left, by whichever door: the
     first sign-in sends people here while none is chosen, and a way out that
     stored nothing would send them straight back. */
  const keepLevel = () => setLevel(level);
  const saveYou = useMutation({
    mutationFn: async () => {
      const n = name.trim();
      if (n && n !== me.DisplayName) await patch("/auth/me", { display_name: n });
    },
    onSuccess: () => {
      keepLevel();
      void qc.invalidateQueries({ queryKey: ["me"] });
      if (manage) setAt(1);
      else navigate("/");
    },
  });

  // --- model ---------------------------------------------------------------
  const engines = (st?.engines ?? []).filter((e) => (e.credentials ?? []).length > 0);
  const [engine, setEngine] = useState("");
  const [kind, setKind] = useState("");
  const [value, setValue] = useState("");
  const chosen: RuntimeInfo | undefined = engines.find((e) => e.name === engine) ?? engines[0];
  const creds = chosen?.credentials ?? [];
  const cred = creds.find((c) => c.kind === kind) ?? creds[0];
  const saveModel = useMutation({
    mutationFn: () =>
      post<{ ok: boolean }>("/setup/engine", { engine: chosen?.name ?? "", kind: cred?.kind ?? "", value }),
    onSuccess: () => {
      setValue("");
      void refresh();
      setAt(2);
    },
  });

  // --- org -------------------------------------------------------------------
  const [orgName, setOrgName] = useState<string | null>(null);
  const [orgText, setOrgText] = useState<string | null>(null);
  const saveOrg = useMutation({
    mutationFn: () =>
      post<{ ok: boolean }>("/setup/org", {
        name: orgName ?? st?.org_name ?? "",
        description: orgText ?? st?.org_description ?? "",
      }),
    onSuccess: () => {
      void refresh();
      setAt(3);
    },
  });

  // --- agent -----------------------------------------------------------------
  const templates = useQuery({
    queryKey: ["templates", i18n.language],
    queryFn: () => api<AgentTemplate[] | null>(`/templates?lang=${encodeURIComponent(i18n.language)}`),
    enabled: manage,
  });
  /* The People department has its own card and its own way into being
     (/setup/people: the department, the grant, the personalisation); its
     template stays in the library and is not offered a second time here. */
  const vorlagen = (templates.data ?? []).filter((v) => birdOf(v) !== PEOPLE);
  /* "own" for the described job, "people" or a template's id; null until
     somebody writes or picks. */
  const [pick, setPick] = useState<string | null>(null);
  const [job, setJob] = useState("");
  const [look] = useState<Look>(() => randomLook());
  const [onboard, setOnboard] = useState(true);
  /* The colleague this flow created. The People department that was there
     before is found through the state instead. */
  const [created, setCreated] = useState<Agent | null>(null);
  const people = useQuery({
    queryKey: ["agent", st?.people_id],
    queryFn: () => api<Agent>(`/agents/${st!.people_id}`),
    enabled: !!st?.people_id && !created,
  });
  const agent: Agent | null = created ?? people.data ?? null;
  /* The People department works in covey itself. */
  const needsAccess = !!agent && agent.slug !== PEOPLE;
  const steps: StepId[] = manage ? ALL.filter((s) => s !== "access" || needsAccess) : ["you"];
  const [connecting, setConnecting] = useState<string | null>(null);
  const mayPeople = me.Role === "org_admin";
  const createAgent = useMutation({
    mutationFn: async () => {
      if (pick === PEOPLE) {
        const res = await post<{ agent: Agent }>(`/setup/people?lang=${encodeURIComponent(i18n.language)}`, { onboard });
        return res.agent;
      }
      if (pick === OWN) {
        const who = await rollAgentName(job.trim());
        return createDescribed({ slug: who.slug, display_name: who.name, look }, job);
      }
      /* A template names a role, not a person: the name is rolled, as
         everywhere an agent comes into being. */
      const role = (templates.data ?? []).find((v) => v.id === pick);
      const rolled = await rollAgentName(role ? `${role.name} ${role.description}` : "");
      const res = await post<{ agent: Agent; warnings: string[] }>(`/templates/${pick}/instantiate`, {
        slug: rolled.slug,
        display_name: rolled.name,
      });
      return res.agent;
    },
    onSuccess: (a) => {
      setCreated(a);
      void refresh();
      void qc.invalidateQueries({ queryKey: ["agents"] });
      setAt(4);
    },
  });

  // --- task ------------------------------------------------------------------
  const [task, setTask] = useState("");
  const istPeople = !!agent && agent.slug === PEOPLE;
  const vorschlaege = istPeople
    ? [t("setup.task.people1"), t("setup.task.people2")]
    : [t("setup.task.other1"), t("setup.task.other2")];
  const start = useMutation({
    mutationFn: async () => {
      const a = agent!;
      const text = task.trim();
      /* Hiring is the person's act (spec/20), and this button says so. */
      if (isDraft(a)) await hireAgent(a.id);
      if (me.TeamSurface) {
        const c = await openDirect({ kind: "agent", id: a.id });
        await postConversationMessage(c.id, text);
        return `/team/${a.id}`;
      }
      /* Without the team surface a first assignment is a backlog task. */
      const title = text.split("\n")[0].slice(0, 120);
      await post(`/agents/${a.id}/tasks`, { title, body: text });
      return `/agents/${a.id}`;
    },
    onSuccess: (to) => {
      void qc.invalidateQueries({ queryKey: ["agents"] });
      void qc.invalidateQueries({ queryKey: ["agent"] });
      navigate(to);
    },
  });

  // --- the way out -------------------------------------------------------------
  const close = useMutation({
    mutationFn: () => post<{ closed: boolean }>("/setup/close"),
    onSuccess: () => {
      void refresh();
      navigate("/agents");
    },
  });
  const reopen = useMutation({
    mutationFn: () => post<{ closed: boolean }>("/setup/reopen"),
    onSuccess: refresh,
  });

  if (at === null) return null;
  const step = steps[at];
  const done = st ? [st.engine_done, st.org_done, st.people_done].filter(Boolean).length : 0;
  const stepName = t(step === "access" ? "newAgent.stepAccess" : `setup.steps.${step}`);
  const position = t("setup.step", { n: at + 1, total: steps.length, name: stepName });

  /* What the foot offers depends on the step: one primary act, and a way past
     it where the step can wait. */
  let primary: { label: string; busy?: boolean; disabled?: boolean; run: () => void };
  let skip: (() => void) | null = null;
  let error: unknown = null;
  /* Where the flow ends without a first task: the draft's own page, as the
     People card led there, or the list. */
  const ende = () => navigate(agent && isDraft(agent) ? `/agents/${agent.id}` : "/agents");

  if (step === "you") {
    primary = {
      label: manage ? t("setup.next") : t("setup.finish"),
      busy: saveYou.isPending,
      run: () => saveYou.mutate(),
    };
    error = saveYou.error;
  } else if (step === "model") {
    if (st!.engine_done) primary = { label: t("setup.next"), run: () => setAt(2) };
    else {
      primary = {
        label: saveModel.isPending ? t("setup.engine.checking") : t("setup.model.next"),
        busy: saveModel.isPending,
        disabled: !value.trim(),
        run: () => saveModel.mutate(),
      };
      skip = () => setAt(2);
      error = saveModel.error;
    }
  } else if (step === "org") {
    primary = {
      label: saveOrg.isPending ? t("setup.saving") : t("setup.org.next"),
      busy: saveOrg.isPending,
      run: () => saveOrg.mutate(),
    };
    skip = () => setAt(3);
    error = saveOrg.error;
  } else if (step === "agent") {
    if (agent && !pick) primary = { label: t("setup.next"), run: () => setAt(4) };
    else {
      primary = {
        label: createAgent.isPending ? t("setup.people.creating") : t("setup.agent.next"),
        busy: createAgent.isPending,
        disabled: !pick || (pick === OWN && !job.trim()),
        run: () => createAgent.mutate(),
      };
      skip = () => setAt(4);
      error = createAgent.error;
    }
  } else if (step === "access") {
    primary = { label: t("setup.next"), run: () => setAt(at + 1) };
  } else {
    if (!agent) primary = { label: t("setup.finish"), run: ende };
    else {
      primary = {
        label: isDraft(agent) ? t("setup.task.hireGo") : t("setup.task.go"),
        busy: start.isPending,
        disabled: !task.trim(),
        run: () => start.mutate(),
      };
      skip = ende;
      error = start.error;
    }
  }

  return (
    <div className="ob">
      <header className="ob-top">
        <span className="ob-brand">
          <BirdMark size={26} />
          covey
        </span>
        <span className="ob-dots" role="img" aria-label={position}>
          {steps.length > 1 && steps.map((s, i) => <i key={s} className={i < at ? "done" : i === at ? "now" : ""} />)}
        </span>
        {manage && st && (
          <span className="ob-exit">
            <span className="ob-progress">{t("setup.progress", { done, total: 3 })}</span>
            {/* The way out, always visible: skippable means that one sees
                it, not that one has to guess it. */}
            <Link className="btn sm" to="/agents" onClick={keepLevel}>
              {done === 3 ? t("setup.finish") : t("setup.later")}
            </Link>
            {/* Finish as it stands (#394): a step one does without should
                not keep setup at the top of the navigation for ever. */}
            {done < 3 && !st.closed && (
              <button
                className="btn sm"
                disabled={close.isPending}
                onClick={() => {
                  keepLevel();
                  close.mutate();
                }}
              >
                {t("setup.close")}
              </button>
            )}
          </span>
        )}
      </header>
      <Refused of={close} />
      {manage && st?.closed && done < 3 && (
        <div className="ob-closed">
          <span>{t("setup.closedNote")}</span>
          <button className="btn sm" onClick={() => reopen.mutate()} disabled={reopen.isPending}>
            {t("setup.reopen")}
          </button>
          <Refused of={reopen} className="text-xs w-full" />
        </div>
      )}

      <form
        className="ob-form"
        onSubmit={(e) => {
          e.preventDefault();
          if (!primary.disabled && !primary.busy) primary.run();
        }}
      >
        <main className="ob-body" key={step}>
          {step === "you" && (
            <>
              <h1>{t("setup.you.title")}</h1>
              <input
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder={t("setup.you.name")}
                aria-label={t("setup.you.name")}
                autoComplete="name"
                autoFocus
              />
              <p className="ob-sub">{t("level.title")}</p>
              <div className="ob-opts">
                {LEVELS.map((l) => (
                  <Option
                    key={l}
                    on={level === l}
                    title={t(`level.${l}`)}
                    text={t(`level.${l}Text`)}
                    onClick={() => setLevelChoice(l)}
                  />
                ))}
              </div>
              <p className="ob-hint">{t("setup.you.hint")}</p>
            </>
          )}

          {step === "model" && (
            <>
              <h1>{t("setup.model.title")}</h1>
              <p>{t("setup.engine.hint")}</p>
              {st!.engine_done ? (
                <p className="ob-note">{t("setup.engine.done")}</p>
              ) : (
                <>
                  {/* The engines and their credentials come from the engine
                      declaration, not from a list here: a new engine brings
                      its own choice. */}
                  <div className="ob-grid" role="group" aria-label={t("setup.engine.engine")}>
                    {engines.map((e) => (
                      <Option
                        key={e.name}
                        on={chosen?.name === e.name}
                        title={e.label || e.name}
                        onClick={() => {
                          setEngine(e.name);
                          setKind("");
                        }}
                      />
                    ))}
                  </div>
                  {creds.length > 1 && (
                    <>
                      <p className="ob-sub">{t("setup.engine.kind")}</p>
                      <div className="ob-grid" role="group" aria-label={t("setup.engine.kind")}>
                        {creds.map((c) => (
                          <Option key={c.kind} on={cred?.kind === c.kind} title={c.label} onClick={() => setKind(c.kind)} />
                        ))}
                      </div>
                    </>
                  )}
                  <div>
                    <label htmlFor="ob-value">{cred?.label ?? t("setup.engine.value")}</label>
                    <input
                      id="ob-value"
                      type="password"
                      value={value}
                      onChange={(e) => setValue(e.target.value)}
                      placeholder={cred?.secret}
                      className="mono"
                      autoComplete="off"
                    />
                    <p className="ob-hint">{t("setup.engine.valueHint", { key: cred?.secret ?? "" })}</p>
                  </div>
                </>
              )}
            </>
          )}

          {step === "org" && (
            <>
              <h1>{t("setup.org.title")}</h1>
              <p>{t("setup.org.hint")}</p>
              <div>
                <label htmlFor="ob-org">{t("setup.org.name")}</label>
                <input id="ob-org" value={orgName ?? st!.org_name} onChange={(e) => setOrgName(e.target.value)} />
              </div>
              <div>
                <label htmlFor="ob-desc">{t("setup.org.description")}</label>
                <textarea
                  id="ob-desc"
                  rows={5}
                  value={orgText ?? st!.org_description}
                  placeholder={t("setup.org.placeholder")}
                  onChange={(e) => setOrgText(e.target.value)}
                />
              </div>
            </>
          )}

          {step === "agent" && (
            <>
              <h1>{t("setup.agent.title")}</h1>
              <p>{t("setup.agent.lead")}</p>
              {created ? (
                <Meet agent={created} text={t("setup.agent.draftNote")} />
              ) : (
                <>
                  <JobBrief
                    on={pick === OWN || (!pick && !st!.people_done)}
                    look={look}
                    job={job}
                    onFocus={() => job.trim() && setPick(OWN)}
                    onChange={(v) => {
                      setJob(v);
                      setPick(v.trim() ? OWN : null);
                    }}
                  />
                  {pick === OWN && <p className="ob-hint">{t("setup.agent.draftNote")}</p>}
                  <p className="ob-sub">{t("newAgent.ready")}</p>
                  <div className="ob-grid">
                    {st!.people_done ? (
                      <Option
                        on={!pick}
                        title={t("setup.agent.people")}
                        text={t("setup.agent.exists")}
                        bird={<Gesicht schluessel={PEOPLE} zustand="working" groesse={46} />}
                        onClick={() => setPick(null)}
                      />
                    ) : (
                      <Option
                        on={pick === PEOPLE}
                        disabled={!mayPeople}
                        title={t("setup.agent.people")}
                        text={mayPeople ? t("setup.people.hint") : t("setup.agent.peopleAdmin")}
                        bird={<Gesicht schluessel={PEOPLE} zustand={pick === PEOPLE ? "working" : "sleeping"} groesse={46} />}
                        onClick={() => setPick(PEOPLE)}
                      />
                    )}
                    {vorlagen.map((v) => (
                      <Option
                        key={v.id}
                        on={pick === v.id}
                        title={v.name}
                        text={v.description}
                        bird={<Gesicht schluessel={birdOf(v)} zustand={pick === v.id ? "working" : "sleeping"} groesse={46} />}
                        onClick={() => setPick(v.id)}
                      />
                    ))}
                  </div>
                  {pick === PEOPLE && (
                    <div className="ob-meet" ref={zeigen}>
                      <Gesicht schluessel={PEOPLE} zustand="waiting" groesse={84} />
                      <div>
                        <b>{t("setup.people.title")}</b>
                        <span>{t("setup.people.lead")}</span>
                        {!st!.llm_available && <span>{t("setup.people.noLLM")}</span>}
                        <label className="ob-check">
                          <input type="checkbox" checked={onboard} onChange={(e) => setOnboard(e.target.checked)} />{" "}
                          {t("setup.people.onboard")}
                        </label>
                      </div>
                    </div>
                  )}
                  {pick && pick !== PEOPLE && pick !== OWN && (
                    <div className="ob-meet" key={pick} ref={zeigen}>
                      <Gesicht schluessel={birdOf(vorlagen.find((v) => v.id === pick))} zustand="waiting" groesse={84} />
                      <div>
                        <b>{vorlagen.find((v) => v.id === pick)?.name}</b>
                        <span>{t("setup.agent.draftNote")}</span>
                      </div>
                    </div>
                  )}
                  {!pick && agent && (
                    <Meet agent={agent} text={t("setup.people.hint")}>
                      <Link to={`/agents/${agent.id}`} onClick={keepLevel}>
                        {t("setup.people.open")}
                      </Link>
                    </Meet>
                  )}
                  <p className="ob-hint">
                    {t("setup.agent.manualText")}{" "}
                    <Link to="/agents" onClick={keepLevel}>
                      {t("setup.agent.manual")}
                    </Link>
                  </p>
                </>
              )}
            </>
          )}

          {step === "access" && agent && (
            <AccessStep agent={agent} canSetUp={canSetUpTargets(me.Role)} onConnect={setConnecting} />
          )}

          {step === "task" &&
            (agent ? (
              <>
                <div className="ob-meet">
                  <Gesicht schluessel={agent.slug} zustand="waiting" groesse={84} />
                  <div>
                    <b>{t("setup.task.ready", { agent: agent.display_name })}</b>
                    <span>{t("setup.task.question")}</span>
                  </div>
                </div>
                <div className="ob-opts">
                  {vorschlaege.map((v) => (
                    <Option key={v} on={task === v} title={v} text={t("setup.task.suggestion")} onClick={() => setTask(v)} />
                  ))}
                </div>
                <input
                  value={task}
                  onChange={(e) => setTask(e.target.value)}
                  placeholder={t("setup.task.own")}
                  aria-label={t("setup.task.own")}
                />
                {isDraft(agent) && (
                  <p className="ob-hint">
                    {t("setup.task.draft", { agent: agent.display_name })}{" "}
                    <Link to={`/agents/${agent.id}`}>{t("setup.task.review")}</Link>
                  </p>
                )}
                {!st!.engine_done && <p className="ob-hint">{t("setup.task.noModel")}</p>}
              </>
            ) : (
              <>
                <h1>{t("setup.task.none")}</h1>
                <p>{t("setup.task.noneText")}</p>
              </>
            ))}

          {error != null && (
            <p className="pub-error" role="alert">
              {fehler(error)}
            </p>
          )}
        </main>

        <footer className="ob-foot">
          <span className="ob-pos">{position}</span>
          {at > 0 && (
            <button type="button" className="btn" onClick={() => setAt(at - 1)}>
              {t("setup.back")}
            </button>
          )}
          {skip && (
            <button type="button" className="btn" onClick={skip}>
              {step === "task" ? t("setup.task.skip") : t("setup.skip")}
            </button>
          )}
          <button className="btn primary" disabled={primary.disabled || primary.busy}>
            {primary.label}
          </button>
        </footer>
      </form>
      {connecting && agent && (
        <TargetSetupWizard
          name={connecting}
          agent={agent.id}
          mayAssign={canSetUpTargets(me.Role)}
          onClose={() => {
            setConnecting(null);
            void qc.invalidateQueries({ queryKey: ["agent-systems", agent.id] });
          }}
        />
      )}
    </div>
  );
}

/* A template is not an agent yet, so it has no slug to hash; the slug its
   bundle names stands in, and the name where it names none. */
function birdOf(v?: AgentTemplate): string {
  const slug = (v?.bundle as { agent?: { slug?: string } } | undefined)?.agent?.slug;
  return slug || v?.name || "?";
}

/* The colleague introduces itself: the bird, the name, a sentence. */
function Meet({ agent, text, children }: { agent: Agent; text: string; children?: React.ReactNode }) {
  const { t } = useTranslation();
  return (
    <div className="ob-meet">
      <Gesicht schluessel={agent.slug} zustand="waiting" groesse={84} />
      <div>
        <b>{t("setup.agent.meet", { name: agent.display_name })}</b>
        {agent.job_title && <span>{agent.job_title}</span>}
        <span>{text}</span>
        {children}
      </div>
    </div>
  );
}
