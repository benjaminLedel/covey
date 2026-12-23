import { useTranslation } from "react-i18next";

export type Einstieg = "help" | "next" | "progress" | "summary";

/** The messages that fit the moment (#928): how far a running task is, what
 *  a result comes to, how to begin. While the agent offers answers of its own
 *  there are none — two rows of buttons are a question about the buttons. */
export function einstiege(lage: { leer: boolean; laeuft: boolean; letzte?: string; eigene: boolean }): Einstieg[] {
  if (lage.eigene) return [];
  if (lage.laeuft) return ["progress"];
  if (lage.leer) return ["help", "next"];
  if (lage.letzte === "result") return ["summary", "next"];
  if (lage.letzte === "answer" || lage.letzte === "note") return ["next"];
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
