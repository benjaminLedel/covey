import { useTranslation } from "react-i18next";
import { LEVELS, setLevel } from "../level";
import { Trupp } from "../public/chrome";
import { Option } from "./Option";
import "../onboarding.css";

/* The one question of the first sign-in (#864): how much of an agent's work
   somebody wants to see. A full page before the app, asked once per person
   and browser; choosing stores the level and the app behind it appears where
   the person was going. */
export default function LevelScreen() {
  const { t } = useTranslation();
  return (
    <main className="ob-level">
      <Trupp wach />
      <h1 className="pub-gross">{t("level.title")}</h1>
      <p className="ob-hint">{t("level.hint")}</p>
      <div className="ob-opts">
        {LEVELS.map((l) => (
          <Option key={l} on={false} title={t(`level.${l}`)} text={t(`level.${l}Text`)} onClick={() => setLevel(l)} />
        ))}
      </div>
    </main>
  );
}
