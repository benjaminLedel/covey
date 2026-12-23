import { useEffect, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link, useSearchParams } from "react-router";
import { allPages, api, type Agent } from "../api";
import Gesicht from "../components/Gesicht";
import PlaceViews from "../components/PlaceViews";
import { WikiBody } from "./agent/wiki";

/* What the agents know, as one library (#926): every page this seat may
   read, newest first, and the open one beside the list. Changing a page
   stays with its agent's memory, one link away. */
export default function Knowledge() {
  const { t, i18n } = useTranslation();
  const [params, setParams] = useSearchParams();
  const open = params.get("page");
  const show = (id: string | null) => setParams(id ? { page: id } : {});
  const [query, setQuery] = useState("");
  const [q, setQ] = useState("");
  useEffect(() => {
    const h = setTimeout(() => setQ(query.trim()), 250);
    return () => clearTimeout(h);
  }, [query]);
  const agents = useQuery({ queryKey: ["agents"], queryFn: () => api<Agent[] | null>("/agents"), staleTime: 60_000 });
  const pages = useQuery({ queryKey: ["all-pages", q], queryFn: () => allPages(q), placeholderData: (old) => old });
  const every = useQuery({ queryKey: ["all-pages", ""], queryFn: () => allPages("") });
  const byId = new Map((agents.data ?? []).map((a) => [a.id, a]));
  const list = pages.data ?? [];
  const library = every.data ?? list;
  const page = [...list, ...library].find((p) => p.id === open);
  const owner = page && byId.get(page.agent_id);
  // A link leads to the page of the same agent; two agents may use one name.
  const linked = (slug: string) => library.find((p) => p.agent_id === page?.agent_id && p.slug === slug);

  return (
    <div className={`ort notes view-list${page ? " hat-notiz" : ""}`}>
      <div className="ort-kopf notes-head">
        <PlaceViews place="knowledge" view="pages" />
      </div>
      {pages.isError && <p className="danger-text text-sm">{(pages.error as Error).message}</p>}
      <div className="notes-layout">
        <div className="notes-list">
          <input
            type="search"
            className="notes-search"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder={t("place.searchPages")}
            aria-label={t("place.searchPages")}
          />
          {pages.isLoading && <p className="muted text-sm">{t("common.loading")}</p>}
          {pages.data && list.length === 0 && <p className="muted text-sm">{t(q ? "team.nichtsGefunden" : "place.noPages")}</p>}
          {list.map((p) => {
            const a = byId.get(p.agent_id);
            return (
              <button key={p.id} type="button" className={`notes-row${p.id === open ? " on" : ""}`} onClick={() => show(p.id)}>
                {a && <Gesicht schluessel={a.slug} zustand={a.killed ? "killed" : a.status === "sleeping" ? "sleeping" : "working"} groesse={28} />}
                <span className="notes-row-text">
                  <span className="notes-row-h">{p.title || p.slug}</span>
                  <span className="notes-row-m">
                    {a && `${t("place.by", { name: a.display_name })} · `}
                    {new Date(p.updated_at).toLocaleDateString(i18n.language, { day: "numeric", month: "short" })}
                  </span>
                </span>
              </button>
            );
          })}
        </div>
        <div className="notes-detail">
          {page ? (
            <article className="ort-seite">
              <button type="button" className="notes-zurueck" onClick={() => show(null)}>
                <span aria-hidden="true">‹</span> {t("place.pages")}
              </button>
              <h2>{page.title || page.slug}</h2>
              {owner && (
                <p className="muted text-sm mb-4">
                  <Link to={`/agents/${owner.id}?tab=memory&page=${encodeURIComponent(page.slug)}`}>
                    {t("place.by", { name: owner.display_name })}
                  </Link>
                </p>
              )}
              <WikiBody
                text={page.content}
                has={(slug) => !!linked(slug)}
                onNav={(slug) => {
                  const next = linked(slug);
                  if (next) show(next.id);
                }}
              />
            </article>
          ) : (
            <p className="notes-empty">{t("place.pickPage")}</p>
          )}
        </div>
      </div>
    </div>
  );
}
