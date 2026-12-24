import { useEffect, useState } from "react";
import { useLocation } from "react-router";
import { useTranslation } from "react-i18next";
import { useQuery } from "@tanstack/react-query";
import { buildInfo } from "../api";
import GitHubLink from "./GitHubLink";
import { NavIcon } from "./navicons";
import { TOUR_AGAIN } from "./Tour";
import { helpTopics, topicForPath } from "../help";

export default function HelpDrawer({ open, onClose, tour }: { open: boolean; onClose: () => void; tour: boolean }) {
  const location = useLocation();
  const { t } = useTranslation();
  const [active, setActive] = useState<string>(topicForPath(location.pathname));

  const build = useQuery({ queryKey: ["version"], queryFn: buildInfo, staleTime: Infinity, retry: false, enabled: open });

  useEffect(() => {
    if (open) setActive(topicForPath(location.pathname));
  }, [open, location.pathname]);

  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [open, onClose]);

  if (!open) return null;

  return (
    <>
      <div className="help-backdrop" onClick={onClose} />
      <aside className="help-drawer" role="dialog" aria-label={t("help.title")}>
        <div className="flex items-center gap-3 mb-4">
          <h2 className="text-[17px]">{t("help.title")}</h2>
          <span className="muted text-xs">
            {t("help.openHint")} <kbd>?</kbd>
          </span>
          <button className="btn sm ml-auto" onClick={onClose} aria-label={t("help.close")}>
            ✕
          </button>
        </div>
        {helpTopics.map((id) => {
          const isOpen = active === id;
          return (
            <section key={id} className="help-topic">
              <button
                className={`help-topic-head ${isOpen ? "open" : ""}`}
                onClick={() => setActive(isOpen ? "" : id)}
                aria-expanded={isOpen}
              >
                <span>{t(`help.topics.${id}.title`)}</span>
                <span className="muted">{isOpen ? "−" : "+"}</span>
              </button>
              {isOpen && (
                <div className="help-body fade">
                  <p>{t(`help.topics.${id}.text`)}</p>
                </div>
              )}
            </section>
          );
        })}
        <div className="help-mehr">
          {tour && (
            <button className="foot-menu-link" onClick={() => { onClose(); window.dispatchEvent(new Event(TOUR_AGAIN)); }}>
              <NavIcon name="compass" />
              {t("tour.titel")}
            </button>
          )}
          <GitHubLink url={build.data?.source} variant="menu" />
        </div>
      </aside>
    </>
  );
}
