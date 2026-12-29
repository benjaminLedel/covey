import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { put, type Setting } from "../../api";
import Section from "../../components/Section";
import { secretValueProps } from "../../noAutofill";

/** Personal and shared subscriptions have distinct secrets. Changing the
 *  selection must never expose an operator's own token to other workspaces. */

const ACCESS = "personal.access";
const URL_ = "personal.endpoint_url";
const TOKEN = "personal.endpoint_token";
const MODEL = "personal.endpoint_model";
const PRICE_IN = "personal.endpoint_price_in";
const PRICE_OUT = "personal.endpoint_price_out";

export const SEVEN = { url: "https://api.educaai.de", models: ["gemma-4-26B-A4B-it", "gpt-oss-120b", "gemma-4-E4B-it"] };

const services = {
  anthropic: { secret: "personal.anthropic_api_key", description: "personal.adminKeyText" },
  subscription: { secret: "personal.claude_subscription", description: "personal.accessSubscriptionText" },
  shared_subscription: { secret: "personal.shared_claude_subscription", description: "personal.accessSharedSubscriptionText" },
  seven: { secret: TOKEN, description: "personal.accessOtherText" },
  endpoint: { secret: TOKEN, description: "personal.accessOtherText" },
} as const;
type Kind = keyof typeof services;

export default function ModelAccess({ settings }: { settings: Setting[] }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const of = (key: string) => settings.find((s) => s.key === key);
  const stored = (of(ACCESS)?.value || "anthropic") as Exclude<Kind, "seven">;
  const now: Kind = stored === "endpoint" && of(URL_)?.value === SEVEN.url ? "seven" : stored;
  const [kind, setKind] = useState<Kind>(now);
  const [secret, setSecret] = useState("");
  const [fields, setFields] = useState<Record<string, string>>({});
  const other = kind === "seven" || kind === "endpoint";
  const secretKey = services[kind].secret;
  const same = kind === now;
  const field = (key: string) => {
    if (fields[key] !== undefined) return fields[key];
    if (kind === "seven" && key === URL_) return SEVEN.url;
    if (kind === "seven" && key === MODEL && !same) return SEVEN.models[0];
    return other && !same ? "" : (of(key)?.value ?? "");
  };
  /* A token belongs to its address: the one stored for another service is
     neither shown as this one's nor sent there. */
  const moved = other && (!same || field(URL_).trim() !== (of(URL_)?.value ?? ""));
  const has = !!of(secretKey)?.set && !moved;
  const values: string[][] = other
    ? [URL_, MODEL, PRICE_IN, PRICE_OUT].map((k) => {
        const v = field(k).trim();
        return [k, k === PRICE_IN || k === PRICE_OUT ? v.replace(",", ".") : v];
      })
    : [];
  const complete = other ? values.every(([, v]) => v !== "") && (kind !== "seven" || has || !!secret.trim()) : has || !!secret.trim();
  const changed = !same || !!secret.trim() || values.some(([k, v]) => v !== (of(k)?.value ?? ""));

  const refresh = () => {
    setSecret("");
    setFields({});
    void qc.invalidateQueries({ queryKey: ["platform", "settings"] });
  };
  const save = useMutation({
    mutationFn: async () => {
      if (secret.trim() || moved) await put(`/platform/settings/${secretKey}`, { value: secret.trim() });
      for (const [k, v] of values) await put(`/platform/settings/${k}`, { value: v });
      // Last: until everything is there the workspaces stay on what they had.
      await put(`/platform/settings/${ACCESS}`, { value: other ? "endpoint" : kind });
    },
    onSuccess: refresh,
  });
  const remove = useMutation({
    mutationFn: () => put(`/platform/settings/${secretKey}`, { value: "" }),
    onSuccess: refresh,
  });
  const busy = save.isPending || remove.isPending;
  const error = (save.error ?? remove.error) as Error | null;
  const text = (key: string, label: string, props: React.InputHTMLAttributes<HTMLInputElement> = {}) => (
    <div>
      <label htmlFor={key}>{label}</label>
      <input
        id={key}
        value={field(key)}
        onChange={(e) => setFields({ ...fields, [key]: e.target.value })}
        style={{ width: "100%" }}
        {...props}
      />
    </div>
  );

  return (
    <Section title={t("personal.adminKey")} desc={t(services[kind].description)}>
      <form
        style={{ maxWidth: 440, display: "grid", gap: 12 }}
        onSubmit={(e) => {
          e.preventDefault();
          save.mutate();
        }}
      >
        <div>
          <label htmlFor="ws-access">{t("personal.access")}</label>
          <select
            id="ws-access"
            value={kind}
            disabled={busy}
            onChange={(e) => {
              setKind(e.target.value as Kind);
              setSecret("");
              setFields({});
            }}
            style={{ width: "100%" }}
          >
            <option value="anthropic">{t("personal.accessAnthropic")}</option>
            <option value="subscription">{t("personal.accessSubscription")}</option>
            <option value="shared_subscription">{t("personal.accessSharedSubscription")}</option>
            <option value="seven">Seven AI</option>
            <option value="endpoint">{t("personal.accessOther")}</option>
          </select>
        </div>
        {kind === "endpoint" && text(URL_, t("personal.accessUrl"), { placeholder: "https://models.example.org", inputMode: "url" })}
        <div>
          <label htmlFor="ws-secret">{t(kind === "anthropic" ? "personal.adminKey" : "personal.accessToken")}</label>
          <input
            id="ws-secret"
            {...secretValueProps}
            type="password"
            disabled={busy}
            value={secret}
            placeholder={
              has
                ? t("personal.adminKeySet")
                : kind === "anthropic"
                  ? "sk-ant-api…"
                  : kind === "subscription" || kind === "shared_subscription"
                    ? "sk-ant-oat…"
                    : kind === "endpoint"
                      ? t("personal.accessTokenHint")
                      : ""
            }
            onChange={(e) => setSecret(e.target.value)}
            style={{ width: "100%" }}
          />
        </div>
        {other && (
          <>
            {text(MODEL, t("personal.accessModel"), kind === "seven" ? { list: "ws-models" } : {})}
            {kind === "seven" && (
              <datalist id="ws-models">
                {SEVEN.models.map((m) => (
                  <option key={m} value={m} />
                ))}
              </datalist>
            )}
            <div className="grid grid-cols-2 gap-3">
              {text(PRICE_IN, t("personal.accessPriceIn"), { inputMode: "decimal" })}
              {text(PRICE_OUT, t("personal.accessPriceOut"), { inputMode: "decimal" })}
            </div>
            <p className="muted text-xs" style={{ marginTop: -6 }}>{t("personal.accessPerMillion")}</p>
          </>
        )}
        {error && <p className="danger-text text-sm" role="alert">{error.message}</p>}
        <div className="flex gap-2">
          <button className="btn primary" disabled={!complete || !changed || busy}>{t("platform.save")}</button>
          {has && (
            <button type="button" className="btn quiet danger" disabled={busy} onClick={() => remove.mutate()}>
              {t("personal.adminKeyRemove")}
            </button>
          )}
        </div>
      </form>
    </Section>
  );
}
