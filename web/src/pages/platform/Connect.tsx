import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, put, type MyConnections, type Setting } from "../../api";
import Section from "../../components/Section";
import { secretValueProps } from "../../noAutofill";

/** The applications covey is registered as with Google and Microsoft, so that
 *  people can connect their own accounts (#985). */

const FELDER = {
  google: { id: "connect.google_client_id", secret: "connect.google_client_secret" },
  microsoft: { id: "connect.microsoft_client_id", secret: "connect.microsoft_client_secret", tenant: "connect.microsoft_tenant" },
} as const;

export default function Connect({ settings }: { settings: Setting[] }) {
  const { t } = useTranslation();
  const meine = useQuery({ queryKey: ["connections"], queryFn: () => api<MyConnections>("/me/connections") });
  const callback = meine.data?.callback;
  return (
    <Section title={t("connect.setupTitle")} desc={t("connect.setupHint")}>
      {meine.data && (
        <p className="ps-hint">
          {callback ? <>{t("connect.redirect")}: <code className="kt-adresse">{callback}</code></> : t("connect.noAddress")}
        </p>
      )}
      <Anbieter name="Google" felder={FELDER.google} settings={settings} hinweis={t("connect.googleHint")} />
      <Anbieter name="Microsoft" felder={FELDER.microsoft} settings={settings} hinweis={t("connect.tenantHint")} />
    </Section>
  );
}

function Anbieter({ name, felder, settings, hinweis }: {
  name: string;
  felder: { id: string; secret: string; tenant?: string };
  settings: Setting[];
  hinweis: string;
}) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const von = (key: string) => settings.find((s) => s.key === key);
  const [neu, setNeu] = useState<Record<string, string>>({});
  const wert = (key: string) => neu[key] ?? von(key)?.value ?? "";
  const geaendert = Object.entries(neu).filter(([k, v]) => v.trim() !== (von(k)?.value ?? "") && !(k === felder.secret && !v.trim()));
  const speichern = useMutation({
    mutationFn: async () => {
      for (const [k, v] of geaendert) await put(`/platform/settings/${k}`, { value: v.trim() });
      // Without an ID there is nothing the secret belongs to.
      if (!wert(felder.id).trim() && von(felder.secret)?.set) await put(`/platform/settings/${felder.secret}`, { value: "" });
    },
    onSuccess: () => setNeu({}),
    onSettled: () => qc.invalidateQueries({ queryKey: ["platform", "settings"] }),
  });
  const setzen = (key: string) => (e: { target: { value: string } }) => setNeu((n) => ({ ...n, [key]: e.target.value }));
  return (
    <form
      className="field-grid two kt-anbieter"
      aria-label={name}
      autoComplete="off"
      onSubmit={(e) => {
        e.preventDefault();
        if (geaendert.length) speichern.mutate();
      }}
    >
      <h3 className="ps-subtitle field-wide">{name}</h3>
      <label>
        {t("connect.clientId")}
        <input value={wert(felder.id)} onChange={setzen(felder.id)} autoCapitalize="none" autoComplete="off" spellCheck={false} />
      </label>
      <label>
        {t("connect.clientSecret")}
        <input type="password" {...secretValueProps} value={neu[felder.secret] ?? ""} placeholder={von(felder.secret)?.set ? t("mailbox.server.kept") : ""} onChange={setzen(felder.secret)} />
      </label>
      {felder.tenant && (
        <label>
          {t("connect.tenant")}
          <input value={wert(felder.tenant)} onChange={setzen(felder.tenant)} autoCapitalize="none" autoComplete="off" spellCheck={false} />
        </label>
      )}
      <p className="ps-hint field-wide">{hinweis}</p>
      {speichern.error && <p className="danger-text text-sm field-wide" role="alert">{(speichern.error as Error).message}</p>}
      <div className="field-wide flex justify-end items-center gap-3">
        {speichern.isSuccess && geaendert.length === 0 && <span className="muted text-sm" role="status">{t("connect.saved")}</span>}
        <button className="btn" disabled={!geaendert.length || speichern.isPending}>{t("connect.save")}</button>
      </div>
    </form>
  );
}
