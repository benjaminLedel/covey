import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link } from "react-router";
import { api, inbox, myThreads, setupIsOpen, type Principal, type SetupState } from "../api";
import { Marke } from "./BirdMark";
import { NavIcon } from "./navicons";
import ShellFoot from "./ShellFoot";
import Tour, { TEAM_TOUR, tourGesehen } from "./Tour";

/* The rail (#388, #389): the thin column of icons at the left of every
 * signed-in page — team, notes, administration; search and the person
 * below. Both shells carry it, the same in both, so it never disappears
 * when one moves from a conversation to the settings: what changes is the
 * column beside it.
 *
 * Without the team surface (#328) there is no team to go to, and the notes
 * live in the console. */
export type RailPlace = "office" | "team" | "workflows" | "notes" | "admin";

export default function Rail({
  me,
  active,
  onLogout,
  onHelp,
  onSearch,
}: {
  me: Principal;
  active: RailPlace;
  onLogout: () => void;
  onHelp: () => void;
  onSearch: () => void;
}) {
  const { t } = useTranslation();
  const team = !!me.TeamSurface;
  const threads = useQuery({
    queryKey: ["threads"],
    queryFn: myThreads,
    refetchInterval: 20_000,
    retry: false,
    enabled: team,
  });
  const unread = (threads.data ?? []).reduce((n, th) => n + th.unread, 0);
  /* The office's number: open decisions, the same query the team's list
     keeps warm. */
  const waiting = useQuery({
    queryKey: ["inbox", "workspace-liste"],
    queryFn: () => inbox({ status: "open", limit: 100 }),
    refetchInterval: 30_000,
    enabled: team,
  });
  const pending = waiting.data?.pending ?? 0;
  /* Setup, while it is not finished (#391): right under the mark, where
     whoever just installed covey looks first. Those not allowed to set up
     get a 403 here and see nothing. */
  const setup = useQuery({
    queryKey: ["setup"],
    queryFn: () => api<SetupState>("/setup/state"),
    retry: false,
    staleTime: 60_000,
  });
  const setupOpen = setupIsOpen(setup.data);
  /* The tour (#402) belongs to the team surface, and the rail is the one
     thing both shells carry — so it lives here, and starts on the first
     visit. */
  const [tour, setTour] = useState(() => team && !tourGesehen());

  // A badge counts unread messages, or on the office open decisions.
  const item = (place: RailPlace, to: string, icon: string, label: string, badge = 0) => (
    <Link
      to={to}
      className={`tm-rail-item${active === place ? " on" : ""}`}
      data-tour={place}
      aria-current={active === place ? "page" : undefined}
      title={label}
      aria-label={
        badge > 0
          ? `${label} · ${place === "office" ? t("team.wartetLead", { count: badge }) : t("team.ungelesen", { count: badge })}`
          : label
      }
    >
      <NavIcon name={icon} />
      {badge > 0 && <span className="tm-rail-zahl">{Math.min(badge, 99)}</span>}
      <span className="tm-rail-wort">{label}</span>
    </Link>
  );

  return (
    <nav className="tm-rail" aria-label={t("team.bereiche")}>
      <Link to={team ? "/" : "/agents"} className="tm-rail-mark" aria-label="covey">
        <Marke size={24} />
        <span className="tm-rail-name">covey</span>
      </Link>
      {setupOpen && (
        <Link to="/setup" className="tm-rail-item tm-rail-setup" title={t("nav.setupPage")} aria-label={t("nav.setupPage")}>
          <NavIcon name="checklist" />
          <span className="tm-rail-punkt" aria-hidden="true" />
          <span className="tm-rail-wort">{t("nav.setupPage")}</span>
        </Link>
      )}
      {team && item("office", "/", "team", t("team.workspace"), pending)}
      {team && item("team", "/team", "chat", t("conversation.title"), unread)}
      {/* Workflows (#560) are their own place, not a setting: the live view
          is daily work, and a workflow crosses departments rather than
          belonging to one. */}
      {item("workflows", "/workflows", "flow", t("nav.workflows"))}
      {item("notes", team ? "/team/notes" : "/notes", "note", t("mobile.notizen"))}
      {item("admin", "/agents", "sliders", t("team.verwaltung"))}
      <span className="tm-rail-luft" />
      <button className="tm-rail-item" data-tour="search" onClick={onSearch} title={`${t("team.suche")} (⌘K)`} aria-label={t("team.suche")}>
        <NavIcon name="search" />
        <span className="tm-rail-wort">{t("team.suche")}</span>
      </button>
      <ShellFoot me={me} onLogout={onLogout} onHelp={onHelp} onTour={team ? () => setTour(true) : undefined} compact />
      {tour && <Tour schritte={TEAM_TOUR} onEnde={() => setTour(false)} />}
    </nav>
  );
}
