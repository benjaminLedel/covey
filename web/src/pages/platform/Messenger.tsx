import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, put, type Setting } from "../../api";
import Section from "../../components/Section";
import { secretValueProps } from "../../noAutofill";

const TOKEN = "messenger.telegram_token";

/** The bot people write to in Telegram (#987). */
export default function Messenger({ settings }: { settings: Setting[] }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const set = !!settings.find((s) => s.key === TOKEN)?.set;
  const [token, setToken] = useState("");
  const stand = useQuery({
    queryKey: ["platform", "messengers"],
    queryFn: () => api<{ telegram?: { bot: string; trouble: string } }>("/platform/messengers"),
    enabled: set,
  });
  const speichern = useMutation({
    mutationFn: (value: string) => put(`/platform/settings/${TOKEN}`, { value }),
    onSuccess: () => setToken(""),
    onSettled: () => {
      qc.invalidateQueries({ queryKey: ["platform"] });
      for (const key of ["messengers", "org-messengers"]) qc.invalidateQueries({ queryKey: [key] });
    },
  });
  const tg = set ? stand.data?.telegram : undefined;
  return (
    <Section title={t("messenger.setupTitle")} desc={t("messenger.setupHint")}>
      <form
        className="field-grid two"
        autoComplete="off"
        onSubmit={(e) => {
          e.preventDefault();
          if (token.trim()) speichern.mutate(token.trim());
        }}
      >
        <label>
          {t("messenger.token")}
          <input type="password" {...secretValueProps} value={token} placeholder={set ? t("mailbox.server.kept") : ""} onChange={(e) => setToken(e.target.value)} />
        </label>
        {tg?.bot && <p className="ps-hint field-wide" role="status">{t("messenger.bot", { name: tg.bot })}</p>}
        {tg?.trouble && <p className="danger-text text-sm field-wide" role="alert">{t("messenger.trouble", { reason: tg.trouble })}</p>}
        {speichern.error && <p className="danger-text text-sm field-wide" role="alert">{(speichern.error as Error).message}</p>}
        <div className="field-wide flex justify-end items-center gap-3">
          {set && <button type="button" className="btn" disabled={speichern.isPending} onClick={() => speichern.mutate("")}>{t("messenger.remove")}</button>}
          <button className="btn" disabled={!token.trim() || speichern.isPending}>{t("connect.save")}</button>
        </div>
      </form>
    </Section>
  );
}
