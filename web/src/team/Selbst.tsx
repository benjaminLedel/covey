import { useEffect, useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { type Agent, patch } from "../api";

/** The positions of the slider as the API names them (agents.IndependenceLevels). */
export const STUFEN = ["ask", "", "decide", "carry"] as const;

const stelle = (a: Agent) => Math.max(0, STUFEN.indexOf((a.independence ?? "") as (typeof STUFEN)[number]));

/** How much the agent decides by itself before it asks (#1060). */
export default function Selbst({ agent: a, darf }: { agent: Agent; darf: boolean }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const gilt = stelle(a);
  const [stufe, setStufe] = useState(gilt);
  useEffect(() => setStufe(gilt), [a.id, gilt]);
  const speichern = useMutation({
    mutationFn: (n: number) => patch(`/agents/${a.id}/independence`, { independence: STUFEN[n] }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["agent", a.id] }),
    onError: () => setStufe(gilt),
  });
  /* Stored when the slider is let go, not at every step on the way. */
  const fertig = () => {
    if (stufe !== gilt && !speichern.isPending) speichern.mutate(stufe);
  };
  const name = a.display_name;
  return (
    <section className="tm-sekt" aria-label={t("team.profil.selbst")}>
      <div className="tm-sekt-kopf">
        <h3>{t("team.profil.selbst")}</h3>
      </div>
      <div className="tm-selbst">
        <strong>{t(`team.profil.selbstStufe${stufe}`)}</strong>
        <input
          type="range"
          min={0}
          max={3}
          step={1}
          value={stufe}
          disabled={!darf}
          aria-label={t("team.profil.selbst")}
          aria-valuetext={t(`team.profil.selbstStufe${stufe}`)}
          onChange={(e) => setStufe(Number(e.target.value))}
          onPointerUp={fertig}
          onKeyUp={fertig}
          onBlur={fertig}
        />
        <div className="tm-selbst-enden" aria-hidden>
          <span>{t("team.profil.selbstStufe0")}</span>
          <span>{t("team.profil.selbstStufe3")}</span>
        </div>
      </div>
      <p className="tm-prof-hinweis">{t(`team.profil.selbstText${stufe}`, { name })}</p>
      <p className="tm-prof-hinweis">
        {t("team.profil.selbstGrenzen")}
        {a.asked_30d !== undefined && ` ${t("team.profil.selbstGefragt", { n: a.asked_30d })}`}
      </p>
      {speichern.isError && <p className="tm-fehler">{(speichern.error as Error).message}</p>}
    </section>
  );
}
