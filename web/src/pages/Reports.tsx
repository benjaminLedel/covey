import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, post, type ContentReport } from "../api";
import { Markdown } from "../components/Markdown";

/* What people have reported (#1033): the open ones first, each with the
 * message as it stood, why, and the one thing to do about it here: say that
 * it has been dealt with. `path` tells the organisation's list from the
 * operators' one for personal workspaces. */
export default function Reports({ path }: { path: "/reports" | "/platform/reports" }) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const list = useQuery({ queryKey: ["reports", path], queryFn: () => api<ContentReport[]>(path) });
  const done = useMutation({
    mutationFn: (id: string) => post<void>(`${path}/${id}/resolve`),
    onSettled: () => qc.invalidateQueries({ queryKey: ["reports", path] }),
  });
  const when = (iso: string) => new Date(iso).toLocaleString(i18n.language, { dateStyle: "medium", timeStyle: "short" });
  return (
    <div>
      <p className="muted text-xs mb-4" style={{ maxWidth: 720 }}>
        {t(path === "/reports" ? "report.listLead" : "report.listLeadOperator")}
      </p>
      {(list.error ?? done.error) && (
        <p className="danger-text text-sm" role="alert">{((list.error ?? done.error) as Error).message}</p>
      )}
      {list.isLoading && <p className="muted text-sm">{t("common.loading")}</p>}
      {list.data?.length === 0 && <p className="muted text-sm">{t("report.listEmpty")}</p>}
      {list.data?.map((r) => (
        <article key={r.id} className="card mb-3" style={{ padding: 14, opacity: r.status === "resolved" ? 0.65 : 1 }}>
          <div className="flex items-baseline gap-2 flex-wrap text-sm">
            <strong>{t(`report.reason.${r.reason}`)}</strong>
            <span className="muted text-xs">
              {t("report.by", { reporter: r.reporter_name || "–", author: r.author_name || "–" })} · {when(r.created_at)}
            </span>
            <span className="flex-1" />
            {r.status === "pending" ? (
              <button className="btn sm" disabled={done.isPending} onClick={() => done.mutate(r.id)}>
                {t("report.resolve")}
              </button>
            ) : (
              <span className="muted text-xs">
                {t("report.resolved", { who: r.resolved_by || "–", when: r.resolved_at ? when(r.resolved_at) : "" })}
              </span>
            )}
          </div>
          {r.note && <p className="text-sm" style={{ margin: "6px 0 0" }}>{r.note}</p>}
          <blockquote className="report-text">
            <Markdown text={r.text} />
          </blockquote>
        </article>
      ))}
    </div>
  );
}
