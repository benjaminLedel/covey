import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link } from "react-router";
import { useTranslation } from "react-i18next";
import { api, istSystemAdmin, post, type Principal } from "../api";
import { Refused } from "../components/Refused";

// Platform diagnostics: what a restart would check here, and which agent
// configs have to catch up after an upgrade.
//
// Both existed only as a subcommand — so only for whoever has a shell on
// the host. The config lint learned the lesson first: a check that nobody
// calls is one that effectively does not exist.

type Finding = {
  ok: boolean;
  blocking: boolean;
  what: string;
  detail: string;
  remedy?: string;
};

type DoctorReport = { findings: Finding[]; blocking: number };

type LintFinding = {
  agent_slug: string;
  rule: string;
  severity: string;
  message: string;
  hint?: string;
};

type AgentFindings = {
  agent_id: string;
  slug: string;
  findings: LintFinding[];
};

/* embedded: under the administration tab the page does not carry its own
   heading — the same rule as for the audit. */
export default function Diagnostics({ me, embedded = false }: { me: Principal; embedded?: boolean }) {
  const { t } = useTranslation();
  /* The doctor reads the whole installation, not this organisation, so it
     is shown to whoever administers the installation. The config lint below
     stays with the organisation. */
  const isAdmin = istSystemAdmin(me);

  const qc = useQueryClient();
  /* The one line the platform cannot handle itself: whether the block
     storage sits in the backup it cannot see — it can only record that
     someone took the duty on. Without this step the notice would stand
     there forever, and a notice without an end is no longer read — the
     one beside it either. */
  const bestaetigen = useMutation({
    mutationFn: (confirmed: boolean) =>
      post<{ confirmed_at: string }>("/platform/doctor/home-store-backup", { confirmed }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["platform-doctor"] }),
  });

  const doctor = useQuery({
    queryKey: ["platform-doctor"],
    queryFn: () => api<DoctorReport>("/platform/doctor"),
    enabled: isAdmin,
  });
  const lint = useQuery({
    queryKey: ["platform-lint"],
    queryFn: () => api<AgentFindings[]>("/platform/lint"),
  });

  return (
    <div className="flex flex-col gap-6">
      <div>
        {!embedded && <h1 className="page-title">{t("diagnostics.title")}</h1>}
        <p className="muted text-sm">{t("diagnostics.intro")}</p>
      </div>

      {isAdmin && (
        <div className="card p-4 flex flex-col gap-2">
          <h2 className="text-[15px]">{t("diagnostics.stateTitle")}</h2>
          <p className="muted text-xs">{t("diagnostics.stateHint")}</p>
          {doctor.isLoading && <p className="muted text-sm">{t("common.loading")}</p>}
          {doctor.isError && (
            <p className="danger-text text-sm">{(doctor.error as Error).message}</p>
          )}
          {doctor.data && (
            <>
              {doctor.data.blocking > 0 && (
                <p className="danger-text text-sm">
                  {t("diagnostics.blocking", { count: doctor.data.blocking })}
                </p>
              )}
              <table className="tbl text-sm">
                <tbody>
                  {doctor.data.findings.map((f) => (
                    <tr key={f.what}>
                      <td style={{ width: 24 }}>
                        {/* Blocking, note, all right — three states, and
                            the middle one is the most common. */}
                        <span
                          title={f.blocking ? t("diagnostics.markBlocking") : f.ok ? t("diagnostics.markOk") : t("diagnostics.markNote")}
                          style={{
                            color: f.blocking ? "var(--text-danger)" : f.ok ? "var(--text-success)" : "var(--text-warning)",
                            fontWeight: 700,
                          }}
                        >
                          {f.blocking ? "×" : f.ok ? "·" : "!"}
                        </span>
                      </td>
                      <td style={{ whiteSpace: "nowrap" }}>{f.what}</td>
                      <td>
                        <div>{f.detail}</div>
                        {f.remedy && <div className="muted text-xs">→ {f.remedy}</div>}
                        {f.what === "home store" && (
                          <button
                            className="btn sm"
                            style={{ marginTop: 6 }}
                            disabled={bestaetigen.isPending}
                            onClick={() => bestaetigen.mutate(f.ok !== true)}
                          >
                            {f.ok
                              ? t("diagnostics.backupWithdraw")
                              : t("diagnostics.backupConfirm")}
                          </button>
                        )}
                        {f.what === "home store" && <Refused of={bestaetigen} />}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </>
          )}
        </div>
      )}

      <div className="card p-4 flex flex-col gap-2">
        <h2 className="text-[15px]">{t("diagnostics.lintTitle")}</h2>
        <p className="muted text-xs">{t("diagnostics.lintHint")}</p>
        {lint.isLoading && <p className="muted text-sm">{t("common.loading")}</p>}
        {lint.data && lint.data.length === 0 && (
          <p className="muted text-sm">{t("diagnostics.lintClean")}</p>
        )}
        {lint.data && lint.data.length > 0 && (
          <table className="tbl text-sm">
            <tbody>
              {lint.data.map((a) => (
                <tr key={a.agent_id}>
                  <td style={{ whiteSpace: "nowrap", verticalAlign: "top" }}>
                    <Link to={`/agents/${a.agent_id}`}>{a.slug}</Link>
                  </td>
                  <td>
                    {a.findings.map((f, i) => (
                      <div key={i} style={{ marginBottom: 4 }}>
                        <span
                          className="text-xs mono"
                          style={{
                            color: f.severity === "warn" ? "var(--text-warning)" : "var(--text-muted)",
                          }}
                        >
                          {f.rule}
                        </span>{" "}
                        {f.message}
                        {f.hint && <div className="muted text-xs">→ {f.hint}</div>}
                      </div>
                    ))}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
