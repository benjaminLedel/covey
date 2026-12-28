import { Zeichen } from "../../components/navicons";
import { useRef, useState } from "react";
import { useMutation, useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import {
  api,
  patch,
  post,
  put,
  setAgentDepartment,
  setAgentSupervisor,
  type Agent,
  type OrgChart,
  type RuntimeInfo,
  type TargetPlugin,
} from "../../api";
import { rollAgentName, slugify } from "../../names";

/* Create an agent, meant as an onboarding.
 *
 * The form before this one asked for display name, slug and runtime — and
 * then stopped. What the agent should be able to DO appeared nowhere: no role,
 * no target system, no supervisor. Afterward you stood on the agent page in
 * front of empty tabs and had to work out for yourself which of the six
 * config files now matters.
 *
 * The flow here instead asks the four questions an onboarding
 * asks — who is this, what is their assignment, what may they do, who is
 * responsible for them — and writes the answers where the platform reads them.
 * Each question also says where it shows up later: that the slug sits in the
 * webhook URL is not visible from the field otherwise.
 *
 * Everything except the name can be skipped. A half-filled agent is
 * better than an assistant that will not let someone continue. */

type Step = "who" | "job" | "may" | "org";
const STEPS: Step[] = ["who", "job", "may", "org"];

export function GuidedCreate({ onBack, onDone }: { onBack: () => void; onDone: (a: Agent) => void }) {
  const { t } = useTranslation();
  const [step, setStep] = useState<Step>("who");

  const [name, setName] = useState("");
  const [slug, setSlug] = useState("");
  const [runtime, setRuntime] = useState("claude-code");
  const [role, setRole] = useState("");
  const [remit, setRemit] = useState("");
  const [systems, setSystems] = useState<Record<string, string[]>>({});
  const [supervisor, setSupervisor] = useState("");
  const [department, setDepartment] = useState("");

  const runtimes = useQuery({ queryKey: ["runtimes"], queryFn: () => api<RuntimeInfo[]>("/runtimes") });
  const targets = useQuery({ queryKey: ["targets"], queryFn: () => api<TargetPlugin[]>("/targets"), select: (all) => all.filter((p) => !p.personal) });
  const org = useQuery({ queryKey: ["org-chart"], queryFn: () => api<OrgChart>("/org/chart") });

  /* The agent once it exists. A step after that can fail; trying again then
     goes on with it instead of creating a second one under the same slug
     (#970). What was corrected in between is corrected on it. */
  const made = useRef<{ agent: Agent; slug: string; name: string; runtime: string } | null>(null);
  const agentFor = async () => {
    const want = { slug: slug.trim(), name: name.trim(), runtime };
    if (!made.current) {
      const agent = await post<Agent>("/agents", { slug: want.slug, display_name: want.name, runtime });
      made.current = { agent, ...want };
      return agent;
    }
    const m = made.current;
    if (m.name !== want.name) {
      await patch(`/agents/${m.agent.id}/name`, { display_name: want.name });
      m.name = want.name;
    }
    if (m.slug !== want.slug) {
      await patch(`/agents/${m.agent.id}/slug`, { slug: want.slug });
      m.slug = want.slug;
    }
    if (m.runtime !== want.runtime) {
      await patch(`/agents/${m.agent.id}/runtime`, { runtime: want.runtime });
      m.runtime = want.runtime;
    }
    return { ...m.agent, slug: m.slug, display_name: m.name, runtime: m.runtime };
  };

  const create = useMutation({
    mutationFn: async () => {
      const agent = await agentFor();
      // The configuration in one pass: what the flow asked for then stands
      // in the same files the editor shows too — there is no
      // second, hidden place for the same statement.
      const files: Record<string, string> = {};
      if (role.trim()) {
        files["SOUL.md"] = `# ${name.trim()}\n\n## ${t("dashboard.guided.configRole")}\n${role.trim()}\n`;
      }
      if (remit.trim()) {
        files["CAPABILITIES.md"] = `# ${t("dashboard.guided.configResponsibilities")}\n\n${remit.trim()}\n`;
      }
      // A system that knows no scopes stands there without one (#970).
      const access = Object.entries(systems).map(([sys, sc]) => `- system: ${sys}${sc.length ? ` scope: ${sc.join(",")}` : ""}`);
      if (access.length > 0) {
        files["ACCESS.md"] = `${access.join("\n")}\n`;
      }
      const boss = org.data?.humans.find((h) => h.id === supervisor);
      if (boss) {
        files["ORG.md"] = `# ${t("dashboard.guided.configOrganisation")}\n\n${t("dashboard.guided.configSupervisor", { name: boss.display_name })}\n`;
      }
      if (Object.keys(files).length > 0) {
        await put(`/agents/${agent.id}/config`, { files });
      }
      if (supervisor) await setAgentSupervisor(agent.id, supervisor);
      if (department) await setAgentDepartment(agent.id, department);
      return agent;
    },
    onSuccess: onDone,
  });

  const idx = STEPS.indexOf(step);
  const last = idx === STEPS.length - 1;

  return (
    <div>
      <ol className="tgt-steps" style={{ marginTop: 4 }}>
        {STEPS.map((k, i) => (
          <li key={k} className={`${i < idx ? "done" : ""} ${k === step ? "at" : ""}`} onClick={() => setStep(k)}>
            <span className="n">{i < idx ? "✓" : i + 1}</span>
            {t(`dashboard.guided.step.${k}`)}
          </li>
        ))}
      </ol>

      <div className="tgt-step-body">
        {step === "who" && (
          <>
            <Field label={t("dashboard.displayName")} hint={t("dashboard.guided.nameHint")}>
              <div className="flex gap-2">
                <input
                  value={name}
                  autoFocus
                  onChange={(e) => {
                    setName(e.target.value);
                    setSlug(slugify(e.target.value));
                  }}
                  style={{ flex: 1 }}
                />
                <button
                  type="button"
                  className="btn"
                  title={t("dashboard.rollDice")}
                  onClick={async () => {
                    const g = await rollAgentName(`${role} ${remit}`);
                    setName(g.name);
                    setSlug(g.slug);
                  }}
                >
                  <Zeichen name="dice" />
                </button>
              </div>
            </Field>
            <Field label={t("dashboard.slug")} hint={t("dashboard.guided.slugHint")}>
              <input value={slug} onChange={(e) => setSlug(e.target.value)} className="mono" />
            </Field>
            <Field label={t("dashboard.selectRuntime")} hint={t("dashboard.guided.runtimeHint")}>
              <select value={runtime} onChange={(e) => setRuntime(e.target.value)}>
                {(runtimes.data ?? []).length === 0 && <option value="claude-code">claude-code</option>}
                {(runtimes.data ?? []).map((rt) => (
                  <option key={rt.name} value={rt.name}>
                    {rt.name}
                  </option>
                ))}
              </select>
            </Field>
          </>
        )}

        {step === "job" && (
          <>
            <Field label={t("dashboard.guided.roleLabel")} hint={t("dashboard.guided.roleHint")}>
              <textarea
                rows={5}
                value={role}
                autoFocus
                placeholder={t("dashboard.guided.rolePlaceholder")}
                onChange={(e) => setRole(e.target.value)}
              />
            </Field>
            <Field label={t("dashboard.guided.remitLabel")} hint={t("dashboard.guided.remitHint")}>
              <input value={remit} onChange={(e) => setRemit(e.target.value)} />
            </Field>
          </>
        )}

        {step === "may" && (
          <>
            <p className="text-xs secondary">{t("dashboard.guided.mayHint")}</p>
            {(targets.data ?? []).filter((p) => p.enabled).length === 0 && (
              <p className="muted text-xs">{t("dashboard.guided.noTargets")}</p>
            )}
            {(targets.data ?? [])
              .filter((p) => p.enabled)
              .map((p) => {
                const picked = systems[p.name] !== undefined;
                const scopes = systems[p.name] ?? [];
                return (
                  <div key={p.name} className="tgt-cred">
                    <label className="text-xs">
                      <input
                        type="checkbox"
                        checked={picked}
                        onChange={(e) =>
                          setSystems((s) => {
                            const next = { ...s };
                            if (e.target.checked) next[p.name] = (p.scopes ?? []).slice(0, 2);
                            else delete next[p.name];
                            return next;
                          })
                        }
                      />{" "}
                      {p.label || p.name}
                    </label>
                    {picked && (p.scopes ?? []).length > 0 && (
                      <div className="tgt-scopes">
                        {(p.scopes ?? []).map((sc) => (
                          <label key={sc} className="text-xs mono">
                            <input
                              type="checkbox"
                              checked={scopes.includes(sc)}
                              onChange={(e) =>
                                setSystems((s) => {
                                  const { [p.name]: had = [], ...rest } = s;
                                  const left = e.target.checked ? [...had, sc] : had.filter((x) => x !== sc);
                                  // Without its last scope the system is off:
                                  // a line without scopes would allow all.
                                  return left.length > 0 ? { ...rest, [p.name]: left } : rest;
                                })
                              }
                            />
                            {sc}
                          </label>
                        ))}
                      </div>
                    )}
                  </div>
                );
              })}
          </>
        )}

        {step === "org" && (
          <>
            <Field label={t("dashboard.guided.supervisorLabel")} hint={t("dashboard.guided.supervisorHint")}>
              <select value={supervisor} onChange={(e) => setSupervisor(e.target.value)}>
                <option value="">—</option>
                {(org.data?.humans ?? []).map((h) => (
                  <option key={h.id} value={h.id}>
                    {h.display_name}
                  </option>
                ))}
              </select>
            </Field>
            <Field label={t("dashboard.guided.departmentLabel")} hint={t("dashboard.guided.departmentHint")}>
              <select value={department} onChange={(e) => setDepartment(e.target.value)}>
                <option value="">—</option>
                {(org.data?.departments ?? []).map((d) => (
                  <option key={d.id} value={d.id}>
                    {d.name}
                  </option>
                ))}
              </select>
            </Field>
          </>
        )}

        {create.isError && (
          <div className="danger-text text-xs">{String((create.error as Error)?.message ?? create.error)}</div>
        )}
      </div>

      <div className="flex gap-2 justify-end" style={{ marginTop: 14 }}>
        <button className="btn" onClick={() => (idx === 0 ? onBack() : setStep(STEPS[idx - 1]))}>
          {t("dashboard.back")}
        </button>
        {!last && (
          <button
            className="btn primary"
            disabled={!name.trim() || !slug.trim()}
            onClick={() => setStep(STEPS[idx + 1])}
          >
            {t("common.next")}
          </button>
        )}
        {last && (
          <button
            className="btn primary"
            disabled={!name.trim() || !slug.trim() || create.isPending}
            onClick={() => create.mutate()}
          >
            {create.isPending ? t("dashboard.creatingAgent") : t("dashboard.createAgentBtn")}
          </button>
        )}
      </div>
    </div>
  );
}

/* A field with the sentence under it that says where the value shows up
   later. That is the actual difference to the old form: the fields were
   the same, only nobody knew what they meant. */
function Field({
  label,
  hint,
  children,
}: {
  label: string;
  hint: string;
  children: React.ReactNode;
}) {
  return (
    <div>
      <label>{label}</label>
      {children}
      <div className="muted text-xs" style={{ marginTop: 3 }}>
        {hint}
      </div>
    </div>
  );
}
