import { useTranslation } from "react-i18next";
import { BUILDS, FACINGS, PLUMAGES, type Look } from "../look";
import Gesicht, { gefiederfarbe, vollerLook } from "./Gesicht";
import "./birdEditor.css";

/** Another bird than the one there is. */
export function randomLook(not?: Look): Look {
  const one = <T,>(list: readonly T[]) => list[Math.floor(Math.random() * list.length)];
  for (;;) {
    const l = { plumage: one(PLUMAGES), build: one(BUILDS), facing: one(FACINGS) };
    if (l.plumage !== not?.plumage) return l;
  }
}

/* Choosing a bird (#888): eight plumages, four builds, two directions. The
   choices are drawn, each in what is already chosen, and named for whoever
   does not see them. The bird itself stands above, drawn by the caller. */
export function BirdEditor({ slug, look, onChange }: { slug: string; look: Look; onChange: (l: Look) => void }) {
  const { t } = useTranslation();
  const now = vollerLook(slug, look);
  return (
    <div className="bird-edit">
      <div className="bird-colours" role="radiogroup" aria-label={t("bird.plumage")}>
        {PLUMAGES.map((p) => (
          <button
            key={p}
            type="button"
            role="radio"
            aria-checked={now.plumage === p}
            aria-label={t(`bird.${p}`)}
            title={t(`bird.${p}`)}
            style={{ background: gefiederfarbe(p) }}
            onClick={() => onChange({ ...now, plumage: p })}
          />
        ))}
      </div>
      <div className="bird-shapes">
        <div role="radiogroup" aria-label={t("bird.build")}>
          {BUILDS.map((b) => (
            <button
              key={b}
              type="button"
              role="radio"
              aria-checked={now.build === b}
              aria-label={t(`bird.${b}`)}
              title={t(`bird.${b}`)}
              onClick={() => onChange({ ...now, build: b })}
            >
              <Gesicht schluessel={slug} look={{ ...now, build: b }} groesse={44} />
            </button>
          ))}
        </div>
        <div role="radiogroup" aria-label={t("bird.facing")}>
          {[...FACINGS].reverse().map((f) => (
            <button
              key={f}
              type="button"
              role="radio"
              aria-checked={now.facing === f}
              aria-label={t(`bird.${f}`)}
              title={t(`bird.${f}`)}
              onClick={() => onChange({ ...now, facing: f })}
            >
              <Gesicht schluessel={slug} look={{ ...now, facing: f }} groesse={44} />
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}
