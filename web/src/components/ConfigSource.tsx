import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link, useLocation } from "react-router";
import { api, del, type ConfigSource } from "../api";
import { ConfirmDialog } from "./Modal";

/* Where the organisation's configuration comes from (#915): the interface, or
   a repository. In the second case the server refuses every change that is not
   made with the key that applies the repository — what stands here only keeps
   people from filling in a form that ends in a refusal. */

const useConfigSource = () =>
  useQuery({
    queryKey: ["config-source"],
    queryFn: () => api<ConfigSource>("/org/config-source"),
    staleTime: 60_000,
  });

/** Whether the configuration is closed because it comes from a repository. */
export const useConfigClosed = () => useConfigSource().data?.managed === true;

function RepositoryLink({ url }: { url: string }) {
  return (
    <a href={url} target="_blank" rel="noreferrer" style={{ overflowWrap: "anywhere" }}>
      {url.replace(/^https?:\/\//, "")}
    </a>
  );
}

const PAGES = ["/agents", "/workflows", "/templates", "/skills", "/org", "/guardrails", "/secrets", "/targets", "/egress", "/infrastructure"];

/** The same said inside a panel, where no page heads the content. */
export function ConfigSourceLine() {
  const { t } = useTranslation();
  const source = useConfigSource().data;
  if (!source?.managed) return null;
  return (
    <p className="muted text-xs" role="note">
      {t("configSource.notice")} <RepositoryLink url={source.repository ?? ""} />
    </p>
  );
}

/** The line above every page whose settings come from the repository. One
 *  place, so that no page has to remember it. */
export function ConfigSourceNotice() {
  const { t } = useTranslation();
  const { pathname } = useLocation();
  const source = useConfigSource().data;
  if (!source?.managed || !PAGES.some((p) => pathname === p || pathname.startsWith(p + "/"))) return null;
  return (
    <div className="card mb-4 text-sm" role="note" style={{ padding: "9px 14px" }}>
      {t("configSource.notice")} <RepositoryLink url={source.repository ?? ""} />
    </div>
  );
}

/** The card in the administration: what is closed since when, and the way out. */
export function ConfigSourceSettings() {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const [asking, setAsking] = useState(false);
  const source = useConfigSource().data;
  const open = useMutation({
    mutationFn: () => del<ConfigSource>("/org/config-source"),
    onSuccess: () => {
      setAsking(false);
      qc.invalidateQueries({ queryKey: ["config-source"] });
    },
  });
  if (!source?.managed) return null;
  return (
    <div className="card mb-4">
      <h2 className="text-sm mb-1" style={{ fontWeight: 600 }}>{t("configSource.title")}</h2>
      <p className="text-xs" style={{ maxWidth: 640 }}>
        <RepositoryLink url={source.repository ?? ""} />
        {source.since && (
          <span className="muted">
            {" · "}
            {t("configSource.since", { date: new Date(source.since).toLocaleDateString(i18n.language) })}
          </span>
        )}
      </p>
      <p className="muted text-xs mb-2" style={{ maxWidth: 640 }}>{t(source.connection ? "configSource.descConnection" : "configSource.desc")}</p>
      {source.key_gone && (
        <p className="danger-text text-xs mb-2" style={{ maxWidth: 640 }}>
          {t("configSource.keyGone")} <Link to="/profile">{t("configSource.keys")}</Link>
        </p>
      )}
      <button className="btn sm" onClick={() => setAsking(true)}>{t("configSource.open")}</button>
      {open.isError && <p className="danger-text text-xs mt-2">{(open.error as Error).message}</p>}
      {asking && (
        <ConfirmDialog
          title={t("configSource.open")}
          confirmLabel={t("configSource.open")}
          danger={false}
          pending={open.isPending}
          onConfirm={() => open.mutate()}
          onClose={() => setAsking(false)}
        >
          {t("configSource.openConfirm")}
        </ConfirmDialog>
      )}
    </div>
  );
}
