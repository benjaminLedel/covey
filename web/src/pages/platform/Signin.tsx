import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, put, type MyConnections, type Setting } from "../../api";
import Section from "../../components/Section";
import { secretValueProps } from "../../noAutofill";

/** The applications covey is registered as with Apple and Google, so that
 *  people can sign in through them (#1017). */

type Field = { key: string; label: string; secret?: boolean; lines?: boolean };

const APPLE: Field[] = [
  { key: "signin.apple_services_id", label: "signin.servicesId" },
  { key: "signin.apple_team_id", label: "signin.teamId" },
  { key: "signin.apple_key_id", label: "signin.keyId" },
  { key: "signin.apple_private_key", label: "signin.privateKey", secret: true, lines: true },
];
const GOOGLE: Field[] = [
  { key: "signin.google_client_id", label: "connect.clientId" },
  { key: "signin.google_client_secret", label: "connect.clientSecret", secret: true },
];

export default function Signin({ settings }: { settings: Setting[] }) {
  const { t } = useTranslation();
  // The same configured address both kinds of redirect are built on.
  const mine = useQuery({ queryKey: ["connections"], queryFn: () => api<MyConnections>("/me/connections") });
  const base = mine.data?.callback ? new URL(mine.data.callback).origin : "";
  return (
    <Section title={t("signin.setupTitle")} desc={t("signin.setupHint")}>
      {mine.data && !base && <p className="ps-hint">{t("connect.noAddress")}</p>}
      <Provider id="apple" name="Apple" fields={APPLE} hint={t("signin.appleHint")} base={base} settings={settings} />
      <Provider id="google" name="Google" fields={GOOGLE} hint={t("signin.googleHint")} base={base} settings={settings} />
    </Section>
  );
}

function Provider({ id, name, fields, hint, base, settings }: {
  id: string;
  name: string;
  fields: Field[];
  hint: string;
  base: string;
  settings: Setting[];
}) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [typed, setTyped] = useState<Record<string, string>>({});
  const stored = (key: string) => settings.find((s) => s.key === key);
  const value = (f: Field) => typed[f.key] ?? (f.secret ? "" : (stored(f.key)?.value ?? ""));
  const changed = fields.filter((f) => f.key in typed && (f.secret ? !!typed[f.key].trim() : typed[f.key].trim() !== (stored(f.key)?.value ?? "")));
  const save = useMutation({
    mutationFn: async () => {
      for (const f of changed) await put(`/platform/settings/${f.key}`, { value: typed[f.key].trim() });
      // Without an ID there is nothing the secret belongs to.
      if (!value(fields[0]).trim())
        for (const f of fields) if (f.secret && stored(f.key)?.set) await put(`/platform/settings/${f.key}`, { value: "" });
    },
    onSuccess: () => setTyped({}),
    onSettled: () => qc.invalidateQueries({ queryKey: ["platform", "settings"] }),
  });
  return (
    <form
      className="field-grid two kt-anbieter"
      aria-label={`${t("signin.setupTitle")}: ${name}`}
      autoComplete="off"
      onSubmit={(e) => {
        e.preventDefault();
        if (changed.length) save.mutate();
      }}
    >
      <h3 className="ps-subtitle field-wide">{name}</h3>
      {base && (
        <p className="ps-hint field-wide">
          {t("signin.redirect")}: <code className="kt-adresse">{`${base}/api/signin/${id}/callback`}</code>
        </p>
      )}
      {fields.map((f) => {
        const props = {
          value: value(f),
          onChange: (e: { target: { value: string } }) => setTyped((n) => ({ ...n, [f.key]: e.target.value })),
          placeholder: f.secret && stored(f.key)?.set ? t("mailbox.server.kept") : "",
          spellCheck: false,
        };
        return (
          <label key={f.key} className={f.lines ? "field-wide" : undefined}>
            {t(f.label)}
            {f.lines ? (
              <textarea rows={4} className="mono" {...secretValueProps} {...props} />
            ) : f.secret ? (
              <input type="password" {...secretValueProps} {...props} />
            ) : (
              <input autoCapitalize="none" autoComplete="off" {...props} />
            )}
          </label>
        );
      })}
      <p className="ps-hint field-wide">{hint}</p>
      {save.error && <p className="danger-text text-sm field-wide" role="alert">{(save.error as Error).message}</p>}
      <div className="field-wide flex justify-end items-center gap-3">
        {save.isSuccess && changed.length === 0 && <span className="muted text-sm" role="status">{t("connect.saved")}</span>}
        <button className="btn" disabled={!changed.length || save.isPending}>{t("connect.save")}</button>
      </div>
    </form>
  );
}
