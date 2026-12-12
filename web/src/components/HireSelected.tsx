import { useEffect, useRef } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { hireApplications, type Agent, type ApplicationResult } from "../api";

/* Hire several applications at once (#792).
 *
 * The server hires each through the single route's own path and refuses a
 * draft whose accesses would not work, naming what is missing. One refusal
 * does not stop the others, so the answer is a list: the count, and per
 * refused draft its name and the reason. */
export function HireSelected({
  picked,
  onDone,
}: {
  picked: string[];
  onDone: (results: ApplicationResult[]) => void;
}) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const mut = useMutation({
    mutationFn: () => hireApplications(picked),
    onSuccess: (out) => {
      qc.invalidateQueries({ queryKey: ["agents"] });
      qc.invalidateQueries({ queryKey: ["onboarding"] });
      onDone(out.results);
    },
  });
  return (
    <span className="flex items-center gap-2">
      <button
        className="btn sm primary"
        disabled={picked.length === 0 || mut.isPending}
        onClick={() => mut.mutate()}
      >
        {t("dashboard.hireSelected", { count: picked.length })}
      </button>
      {mut.isError && (
        <span className="danger-text text-xs">{String((mut.error as Error)?.message ?? mut.error)}</span>
      )}
    </span>
  );
}

/* Select every application at once (#805). An org that drafts a whole team
 * should not have to tick thirteen boxes before hiring them. Half a selection
 * shows as indeterminate, and a click from there selects the rest. The hire
 * button still names the count, so selecting all does not skip the decision. */
export function SelectAllApplications({
  ids,
  picked,
  onChange,
}: {
  ids: string[];
  picked: string[];
  onChange: (picked: string[]) => void;
}) {
  const { t } = useTranslation();
  const box = useRef<HTMLInputElement>(null);
  const count = ids.filter((id) => picked.includes(id)).length;
  const all = ids.length > 0 && count === ids.length;
  const some = count > 0 && !all;
  useEffect(() => {
    if (box.current) box.current.indeterminate = some;
  }, [some]);
  return (
    <label className="flex items-center gap-1 text-xs secondary">
      <input
        ref={box}
        type="checkbox"
        checked={all}
        disabled={ids.length === 0}
        onChange={() => onChange(all ? [] : [...ids])}
      />
      {t(all ? "dashboard.deselectAllApplications" : "dashboard.selectAllApplications")}
    </label>
  );
}

/** What a batch did, in one line plus one line per refused draft. */
export function HireSelectedResult({ results, drafts }: { results: ApplicationResult[]; drafts: Agent[] }) {
  const { t } = useTranslation();
  const ok = results.filter((r) => r.ok).length;
  const name = (id: string) => drafts.find((a) => a.id === id)?.display_name ?? id;
  return (
    <div className="text-xs mb-2" role="status">
      <div className="secondary">{t("dashboard.hireSelectedResult", { ok, failed: results.length - ok })}</div>
      {results
        .filter((r) => !r.ok)
        .map((r) => (
          <div key={r.id} className="danger-text">
            {name(r.id)} — {t("dashboard.notReady", { why: r.error ?? "" })}
          </div>
        ))}
    </div>
  );
}
