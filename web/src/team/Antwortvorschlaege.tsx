import { useTranslation } from "react-i18next";
import type { ChatEntry } from "../api";

/** The last question of each task that still waits. A task may ask several
 *  times, and every one of its questions carries the task's state: only the
 *  newest is open, the earlier ones were answered (#903). */
export function offeneFragen(entries: ChatEntry[]): Set<ChatEntry> {
  const je = new Map<string, ChatEntry>();
  for (const e of entries) if (e.kind === "question" && e.task_id) je.set(e.task_id, e);
  return new Set([...je.values()].filter((e) => e.task_state === "blocked"));
}

/** The short answers an agent offers beside its question (#903). A tap sends
 *  the words as they stand. */
export default function Antwortvorschlaege({
  liste,
  gesperrt,
  onWahl,
}: {
  liste?: string[];
  gesperrt?: boolean;
  onWahl: (text: string) => void;
}) {
  const { t } = useTranslation();
  if (!liste || liste.length === 0) return null;
  return (
    <div className="tm-antwortwahl" role="group" aria-label={t("chat.suggestions")}>
      {liste.map((s) => (
        <button key={s} type="button" disabled={gesperrt} onClick={() => onWahl(s)}>
          {s}
        </button>
      ))}
    </div>
  );
}
