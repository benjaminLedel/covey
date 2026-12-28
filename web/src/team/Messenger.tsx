import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, del, patch, post, type MyMessenger } from "../api";
import Section from "../components/Section";

/* A person's own link to a messenger (#987): made with a code that only this
   login gets, and ended here or there. */

export const MESSENGER: Record<string, string> = { telegram: "Telegram" };

export function MeineMessenger() {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [sicher, setSicher] = useState(false);
  const beginnen = useMutation({
    mutationFn: (channel: string) => post<{ url: string; expires_at: string }>(`/me/messengers/${channel}`, {}),
  });
  const meine = useQuery({
    queryKey: ["messengers"],
    queryFn: () => api<MyMessenger[]>("/me/messengers"),
    // The link is made in the messenger: look while somebody is on the way.
    refetchInterval: (q) => (beginnen.data && !q.state.data?.some((m) => m.link) ? 3000 : false),
  });
  const neu = (list: MyMessenger[]) => qc.setQueryData(["messengers"], list);
  const alles = useMutation({
    mutationFn: ({ channel, everything }: { channel: string; everything: boolean }) => patch<MyMessenger[]>(`/me/messengers/${channel}`, { everything }),
    onSuccess: neu,
  });
  const trennen = useMutation({
    mutationFn: (channel: string) => del<MyMessenger[]>(`/me/messengers/${channel}`),
    onSuccess: neu,
    onSettled: () => {
      setSicher(false);
      beginnen.reset();
    },
  });
  if (!meine.data?.length) return null;
  const fehler = (beginnen.error ?? alles.error ?? trennen.error) as Error | null;
  return (
    <Section title={t("messenger.title")} desc={t("messenger.desc")}>
      <div className="ps-rows" id="messengers">
        {meine.data.map(({ channel, available, link }) => {
          const name = MESSENGER[channel] ?? channel;
          const url = !link && beginnen.variables === channel ? beginnen.data?.url : undefined;
          return (
            <div key={channel} role="group" aria-label={name}>
              <div className="ps-row wide">
                <span className="ps-value">
                  <span>{link?.name ? `${name}: ${link.name}` : name}</span>
                  {link && !available && <span className="ps-hint danger-text">{t("messenger.off")}</span>}
                  {url && <span className="ps-hint" role="status">{t("messenger.start", { messenger: name })}</span>}
                </span>
                {link ? (
                  <button className={sicher ? "btn sm danger" : "btn sm"} disabled={trennen.isPending} onClick={() => (sicher ? trennen.mutate(channel) : setSicher(true))}>
                    {t(sicher ? "team.profil.wirklich" : "messenger.end")}
                  </button>
                ) : url ? (
                  <a className="btn primary sm" href={url} target="_blank" rel="noreferrer">{t("messenger.open", { messenger: name })}</a>
                ) : (
                  <button className="btn sm" disabled={beginnen.isPending} onClick={() => beginnen.mutate(channel)}>{t("messenger.connect")}</button>
                )}
              </div>
              {link && (
                <label className="kt-agenten">
                  <span>
                    <input type="checkbox" checked={link.everything} disabled={alles.isPending} onChange={(e) => alles.mutate({ channel, everything: e.target.checked })} />{" "}
                    {t("messenger.everything")}
                  </span>
                </label>
              )}
              <p className="ps-hint">{t("messenger.stored", { messenger: name })}</p>
            </div>
          );
        })}
      </div>
      {fehler && <p className="danger-text text-sm" role="alert">{fehler.message}</p>}
    </Section>
  );
}
