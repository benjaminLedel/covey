/** What a mutation tells about its last call. */
type Call<V> = { error: unknown; submittedAt: number; variables: V | undefined };

/** What the server said to an action it refused, to stand beside the control
 *  that asked for it (#967).
 *
 *  Several actions behind one group of controls share one line: the last one
 *  speaks, so a refusal goes away once something else there has worked. In a
 *  list, `at` says whether the call was made in this row. */
export function Refused<V = unknown>({
  of,
  at,
  className = "text-xs",
}: {
  of: Call<V> | Call<V>[];
  at?: (variables: V) => boolean;
  className?: string;
}) {
  const last = (Array.isArray(of) ? of : [of]).reduce((a, b) => (b.submittedAt > a.submittedAt ? b : a));
  if (!last.error) return null;
  if (at && (last.variables === undefined || !at(last.variables))) return null;
  return (
    <p className={`danger-text ${className}`} role="alert" style={{ margin: "6px 0 0" }}>
      {(last.error as Error).message ?? String(last.error)}
    </p>
  );
}

/** Part of the `key` of a control that shows the choice by itself: after a
 *  refusal the control starts over from what the server holds (#969). */
export const settled = (m: { isError: boolean; submittedAt: number }) => (m.isError ? m.submittedAt : 0);
