import { useTranslation } from "react-i18next";

export type Einstieg = "help" | "progress";

/** The messages that fit whatever the subject is (#928): how far a running
 *  task is, and in an empty conversation what the agent can do. What could
 *  follow an answer depends on what was said, so it is written for that
 *  message and stands beside it (#933). */
export function einstiege(lage: { leer: boolean; laeuft: boolean; eigene: boolean }): Einstieg[] {
  if (lage.eigene) return [];
  if (lage.laeuft) return ["progress"];
  if (lage.leer) return ["help"];
  return [];
}

/** A tap sends the words as they stand. */
export default function Einstiege({ liste, gesperrt, onWahl }: { liste: Einstieg[]; gesperrt: boolean; onWahl: (text: string) => void }) {
  const { t } = useTranslation();
  if (liste.length === 0) return null;
  return (
    <div className="tm-antwortwahl tm-einstiege" role="group" aria-label={t("chat.suggestions")}>
      {liste.map((k) => (
        <button key={k} type="button" disabled={gesperrt} onClick={() => onWahl(t(`chat.suggest.${k}`))}>
          {t(`chat.suggest.${k}`)}
        </button>
      ))}
    </div>
  );
}
