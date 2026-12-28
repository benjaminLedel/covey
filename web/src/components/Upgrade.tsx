import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { post } from "../api";
import Section from "./Section";

/** Asks the operator for more than the workspace has (#1000). Stands only
 *  where the operator has said who reads it. */
export default function Upgrade({ askedAt }: { askedAt?: string }) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const [note, setNote] = useState("");
  const ask = useMutation({
    mutationFn: () => post("/me/workspace/upgrade", { note: note.trim() }),
    onSettled: () => qc.invalidateQueries({ queryKey: ["workspace"] }),
  });
  return (
    <Section title={t("personal.upgrade")} desc={askedAt ? undefined : t("personal.upgradeText")}>
      {askedAt ? (
        <p className="text-sm" role="status">
          {t("personal.upgradeAsked", {
            date: new Date(askedAt).toLocaleDateString(i18n.language, { day: "numeric", month: "long" }),
          })}
        </p>
      ) : (
        <form
          onSubmit={(e) => {
            e.preventDefault();
            ask.mutate();
          }}
        >
          <label htmlFor="upgrade-note" className="text-sm">{t("personal.upgradeNote")}</label>
          <textarea id="upgrade-note" rows={3} maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} />
          {ask.isError && <p className="danger-text text-sm" role="alert">{(ask.error as Error).message}</p>}
          <button className="btn primary mt-2" disabled={ask.isPending}>{t("personal.upgradeSend")}</button>
        </form>
      )}
    </Section>
  );
}
