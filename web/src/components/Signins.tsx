import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { useLocation } from "react-router";
import { api, del, post } from "../api";
import { Mark, PROVIDER } from "../public/ProviderButtons";
import { Refused } from "./Refused";
import Section from "./Section";

export type MySignins = { offered: string[]; connected: { provider: string; email: string }[]; password: boolean };

export const useSignins = () => useQuery({ queryKey: ["signins"], queryFn: () => api<MySignins>("/me/signins") });

/* Leaves for the provider's page. Separate so that a test can watch it. */
export const leave = { to: (url: string) => window.location.assign(url) };

/** Apple and Google as a way to sign in (#1017): connect and disconnect. */
export default function Signins() {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const mine = useSignins();
  const failed = new URLSearchParams(useLocation().search).get("signin_error");
  const connect = useMutation({
    mutationFn: (p: string) => post<{ url: string }>(`/me/signins/${p}`, {}),
    onSuccess: ({ url }) => leave.to(url),
  });
  const disconnect = useMutation({
    mutationFn: (p: string) => del(`/me/signins/${p}`),
    onSettled: () => qc.invalidateQueries({ queryKey: ["signins"] }),
  });
  if (!mine.data) return null;
  const { offered, connected } = mine.data;
  const rows = [...new Set([...connected.map((c) => c.provider), ...offered])].filter((p) => PROVIDER[p]).sort();
  if (rows.length === 0) return null;
  return (
    <Section title={t("signin.title")} desc={t("signin.desc")}>
      {failed && (
        <p className="danger-text text-sm" role="alert">
          {t(`login.ssoError.${failed}`, t("login.ssoError.signin_failed"))}
        </p>
      )}
      <div className="ps-rows">
        {rows.map((p) => {
          const c = connected.find((x) => x.provider === p);
          return (
            <div key={p} className="ps-row wide" role="group" aria-label={PROVIDER[p]}>
              <span className="ps-value">
                <span className="flex items-center gap-2">
                  <Mark provider={p} />
                  {PROVIDER[p]}
                </span>
                {c && <span className="ps-hint">{c.email || t("signin.connected")}</span>}
              </span>
              {c ? (
                <button className="btn sm" disabled={disconnect.isPending} onClick={() => disconnect.mutate(p)}>
                  {t("signin.disconnect")}
                </button>
              ) : (
                <button className="btn sm" disabled={connect.isPending || connect.isSuccess} onClick={() => connect.mutate(p)}>
                  {t("signin.connect")}
                </button>
              )}
            </div>
          );
        })}
      </div>
      <Refused of={[connect, disconnect]} />
    </Section>
  );
}
