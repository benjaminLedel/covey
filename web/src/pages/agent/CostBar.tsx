import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import {
  api,
  totalInput,
  type CostSummary,
} from "../../api";
import { exact, fmtCount, fmtUSD } from "../../format";

// CostBar is the most read line of numbers in the interface — it stands above
// every agent. It wrote its numbers itself for a long time: four decimal
// places on a four-figure amount and tokens with English commas, while on the
// same page next to it `61,74 $ / Stück` stood in the agreed form.
//
// The shortened number is for skimming; whoever checks an invoice needs the
// digits and finds them in the tooltip next to it (exact).
//
// With a cap, the budget column reads the cap against what counts for it: the
// spend of the current period. For a monthly cap that is not the total beside
// it, and showing only the total made "50 $" look used up in the second month.
export function CostBar({
  agentId,
  budget,
  period = "lifetime",
  spent,
  pausedUntil,
}: {
  agentId: string;
  budget: number;
  period?: "lifetime" | "month";
  spent?: number;
  pausedUntil?: string;
}) {
  const { t, i18n } = useTranslation();
  const cost = useQuery({
    queryKey: ["cost", agentId],
    queryFn: () => api<CostSummary>(`/agents/${agentId}/cost`),
  });
  const c = cost.data;
  if (!c) return null;
  const ein = totalInput(c);
  const cached = c.cache_read_tokens + c.cache_creation_tokens;
  return (
    <div className="card cost-bar flex flex-wrap gap-x-8 gap-y-3 text-sm">
      <div>
        <div className="muted text-xs">{t("agent.cost.total")}</div>
        <div className="font-medium" title={`${c.total_usd} $`}>
          {fmtUSD(c.total_usd)}
        </div>
      </div>
      <div>
        <div className="muted text-xs">{t("agent.cost.tokens")}</div>
        <div className="font-medium" title={`${exact(ein)} / ${exact(c.output_tokens)}`}>
          {fmtCount(ein)} / {fmtCount(c.output_tokens)}
        </div>
        <div className="muted text-xs" title={exact(cached)}>
          {t("agent.cost.cached", { n: fmtCount(cached) })}
        </div>
      </div>
      <div>
        <div className="muted text-xs">{t("agent.cost.runs")}</div>
        <div className="font-medium" title={exact(c.entries)}>
          {fmtCount(c.entries)}
        </div>
      </div>
      <div>
        <div className="muted text-xs">{t("agent.cost.budget")}</div>
        <div className="font-medium">
          {budget <= 0
            ? t("agent.cost.noCap")
            : spent === undefined
              ? fmtUSD(budget)
              : t(period === "month" ? "agent.cost.budgetSpentMonth" : "agent.cost.budgetSpent", {
                  spent: fmtUSD(spent),
                  cap: fmtUSD(budget),
                })}
        </div>
        {budget > 0 && period === "month" && spent === undefined && (
          <div className="muted text-xs">{t("agent.cost.perMonth")}</div>
        )}
        {pausedUntil && (
          <div className="muted text-xs">
            {t("agent.cost.resumesOn", {
              date: new Date(pausedUntil).toLocaleDateString(i18n.language, { day: "numeric", month: "long" }),
            })}
          </div>
        )}
      </div>
    </div>
  );
}
