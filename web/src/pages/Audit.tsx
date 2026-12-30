import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, auditConversations, type AuditEntry, type ContentReport } from "../api";
import { useSearchParams } from "react-router";
import AuditGespraeche from "./AuditGespraeche";
import Reports from "./Reports";

// Supervision → Audit: what PEOPLE have done on the platform.
//
// The counterpart to the recording, which shows the agents. Only both halves
// together give accountability: without this one, someone could delete a
// guard rail, let the agent work and create the rule again — the
// recording would show a flawless run.
//
// Deliberately without request bodies: they would hold secret values. What is
// kept is who touched what when.
/** `embedded` drops the own page header — the administration panel
 *  brings its own. The entry count stays: it is not a
 *  heading, but the result of the query. */
export default function Audit({ embedded }: { embedded?: boolean }) {
  const { t } = useTranslation();
  const [nurFehlschlaege, setNurFehlschlaege] = useState(false);
  const [suche, setSuche] = useState("");

  const spur = useQuery({
    queryKey: ["audit"],
    queryFn: () => api<AuditEntry[]>("/audit?limit=300"),
    refetchInterval: 15000,
  });
  /* The conversations (#440) are for org admin and auditor; for security
     the server says no, and then there is no second tab. */
  const [params] = useSearchParams();
  const [ansicht, setAnsicht] = useState<"aktionen" | "gespraeche" | "meldungen">(
    params.get("view") === "reports" ? "meldungen" : "aktionen",
  );
  /* What was reported (#1033) is for the administrators alone. */
  const meldungen = useQuery({
    queryKey: ["reports", "/reports"],
    queryFn: () => api<ContentReport[]>("/reports"),
    retry: false,
  });
  const offene = meldungen.data?.filter((r) => r.status === "pending").length ?? 0;
  const gespraeche = useQuery({
    queryKey: ["audit", "conversations"],
    queryFn: auditConversations,
    retry: false,
  });

  const eintraege = (spur.data ?? []).filter((e) => {
    if (nurFehlschlaege && e.status < 400) return false;
    const q = suche.trim().toLowerCase();
    if (!q) return true;
    return (e.path + " " + e.actor_email + " " + e.method).toLowerCase().includes(q);
  });

  return (
    <div>
      <div className="flex items-center gap-3 mb-1 flex-wrap">
        {!embedded && <h1 className="page-title">{t("audit.title")}</h1>}
        {/* While the query ran, this read "0 entries" — for an audit
            trail the worst conceivable false statement: its absence looks
            like "nothing happened". The same goes for one that failed. */}
        <span className="muted text-sm">
          {ansicht !== "aktionen" ? null : spur.data !== undefined ? t("audit.count", { count: eintraege.length }) : spur.isLoading ? t("common.loading") : null}
        </span>
        <span className="flex-1" />
        {gespraeche.data && (
          <div className="seg" role="tablist" aria-label={t("audit.title")}>
            <button className={ansicht === "aktionen" ? "active" : ""} onClick={() => setAnsicht("aktionen")}>
              {t("audit.tabActions")}
            </button>
            <button className={ansicht === "gespraeche" ? "active" : ""} onClick={() => setAnsicht("gespraeche")}>
              {t("audit.tabConversations")}
            </button>
            {meldungen.data && (
              <button className={ansicht === "meldungen" ? "active" : ""} onClick={() => setAnsicht("meldungen")}>
                {t("report.tab")}{offene > 0 ? ` (${offene})` : ""}
              </button>
            )}
          </div>
        )}
      </div>
      {ansicht === "meldungen" && meldungen.data ? (
        <Reports path="/reports" />
      ) : ansicht === "gespraeche" && gespraeche.data ? (
        <AuditGespraeche daten={gespraeche.data} />
      ) : (
      <>
      <p className="muted text-xs mb-4" style={{ maxWidth: 720 }}>
        {t("audit.lead")}
      </p>

      <div className="card mb-3 flex items-center gap-3 flex-wrap" style={{ padding: "9px 14px" }}>
        <input
          value={suche}
          onChange={(e) => setSuche(e.target.value)}
          placeholder={t("audit.searchPlaceholder")}
          style={{ minWidth: 260 }}
        />
        <label className="flex items-center gap-2 text-xs">
          <input
            type="checkbox"
            checked={nurFehlschlaege}
            onChange={(e) => setNurFehlschlaege(e.target.checked)}
          />
          {t("audit.onlyRejected")}
        </label>
      </div>

      <div className="card" style={{ padding: 0, overflowX: "auto" }}>
        {spur.isError && (
          <p className="danger-text text-xs" style={{ padding: 14 }}>
            {(spur.error as Error).message}
          </p>
        )}
        {spur.data && eintraege.length === 0 && (
          <p className="muted text-sm" style={{ padding: "18px 14px" }}>
            {t("audit.empty")}
          </p>
        )}
        {eintraege.length > 0 && (
          <table className="tbl">
            <thead>
              <tr>
                <th style={{ width: 150 }}>{t("audit.colTime")}</th>
                <th style={{ width: 220 }}>{t("audit.colActor")}</th>
                <th style={{ width: 80 }}>{t("audit.colMethod")}</th>
                <th>{t("audit.colPath")}</th>
                <th style={{ width: 70 }}>{t("audit.colStatus")}</th>
              </tr>
            </thead>
            <tbody>
              {eintraege.map((e) => (
                <tr key={e.id}>
                  <td className="muted text-xs">{new Date(e.created_at).toLocaleString()}</td>
                  <td className="text-xs">
                    {e.actor_email}
                    <span className="muted"> · {e.actor_role}</span>
                  </td>
                  <td className="mono text-xs">{e.method}</td>
                  <td
                    className="mono text-xs"
                    style={{ maxWidth: 0, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}
                    title={e.path}
                  >
                    {e.path.replace("/api/v1", "")}
                  </td>
                  <td className="mono text-xs">
                    <span className={`badge ${e.status >= 400 ? "st-failed" : "st-done"}`}>{e.status}</span>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
      </>
      )}
    </div>
  );
}
