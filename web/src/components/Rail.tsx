import { useEffect, useState, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link } from "react-router";
import { api, inbox, myThreads, setupIsOpen, type Principal, type SetupState } from "../api";
import { Marke } from "./BirdMark";
import { inWorkspace } from "../places";
import { canManage } from "../pages/agent/roles";
import { MenuButton, type MenuItem } from "./Menu";
import { NavIcon } from "./navicons";
import { useNarrow } from "./ConsoleDrawer";
import ShellFoot from "./ShellFoot";
import Tour, { TEAM_TOUR, TOUR_AGAIN, tourGesehen } from "./Tour";

/* The areas of every signed-in page (#388, #389, #926): team, conversations,
 * tasks, knowledge, administration — with search and the person. Both shells
 * use it, so it stays when one moves from a conversation to the settings:
 * what changes is the column beside it, which the shell passes as children.
 *
 * It takes three forms (#864), and the DOM order follows what is seen, so
 * that the focus order does too:
 *  - wide: one sidebar — mark, search, areas, the column, the person;
 *  - narrow: a rail of icons with search and the person at its foot;
 *  - phone: a floating tab bar; search and the person move into the page's
 *    top bar, which the shell offers as `toolsSlot`.
 *
 * Without the team surface (#328) there is no team to go to, and the notes
 * live in the console. */
export type RailPlace = "live" | "team" | "tasks" | "knowledge" | "admin";

/** Below this width the rail is a tab bar. The team shell lets list and
 *  conversation take turns at the same break; app.css has the same number. */
export const PHONE = "(max-width: 720px)";

export default function Rail({
  me,
  active,
  onLogout,
  onHelp,
  onSearch,
  toolsSlot,
  searchBelow = false,
  children,
}: {
  me: Principal;
  active: RailPlace;
  onLogout: () => void;
  onHelp: () => void;
  onSearch: () => void;
  /** Where search and the person go on a phone. Without one, no top bar is
      on screen (an open conversation). */
  toolsSlot?: HTMLElement | null;
  /** The column below has the magnifier at its head; it is not shown twice (#936). */
  searchBelow?: boolean;
  /** The area's own column: conversations, notes or the console's pages. */
  children?: ReactNode;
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
  /* The team page's number: open decisions, the same query the team's list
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
  // Asked for in the help, which the shell holds.
  useEffect(() => {
    const again = () => setTour(team);
    window.addEventListener(TOUR_AGAIN, again);
    return () => window.removeEventListener(TOUR_AGAIN, again);
  }, [team]);
  const phone = useNarrow(PHONE);
  const wide = !useNarrow();

  // A badge counts unread messages, or on the team page open decisions.
  const item = (place: RailPlace, to: string, icon: string, label: string, badge = 0) => (
    <Link
      to={to}
      className={`tm-rail-item${active === place ? " on" : ""}`}
      data-tour={place}
      aria-current={active === place ? "page" : undefined}
      title={label}
      aria-label={
        badge > 0
          ? `${label} · ${place === "live" ? t("team.wartetLead", { count: badge }) : t("team.ungelesen", { count: badge })}`
          : label
      }
    >
      <NavIcon name={icon} />
      {badge > 0 && <span className="tm-rail-zahl">{Math.min(badge, 99)}</span>}
      <span className="tm-rail-wort">{label}</span>
    </Link>
  );

  const search = (
    <button
      className={phone ? "icon-btn kopf-suche" : "tm-rail-item"}
      data-tour="search"
      onClick={onSearch}
      title={`${t("team.suche")} (⌘K)`}
      aria-label={t("team.suche")}
    >
      <NavIcon name="search" />
      {!phone && !wide && <span className="tm-rail-wort">{t("team.suche")}</span>}
    </button>
  );
  /* What can be started, from every page, at the place the apps have it (#940). */
  const beginnen: MenuItem[] = [
    ...(team ? [{ icon: "chat", label: t("conversation.new"), to: "/team", state: { neu: true } }] : []),
    ...(canManage(me.Role) ? [{ icon: "robot", label: t("dashboard.createAgentBtn"), to: "/agents/new" }] : []),
    { icon: "note", label: t("mobile.notizNeu"), to: team ? "/team/notes/new" : "/notes" },
  ];
  const plus = (
    <MenuButton
      icon="plus"
      label={t("mobile.neu")}
      className={phone ? "icon-btn kopf-suche" : "tm-rail-item tm-rail-neu"}
      wrap="menu-ort tm-rail-plus"
      items={beginnen}
    />
  );
  const person = (
    <ShellFoot me={me} onLogout={onLogout} onHelp={onHelp} row={wide} />
  );

  return (
    <>
      <nav className="tm-rail" aria-label={t("team.bereiche")}>
        <Link to={team ? "/" : "/agents"} className="tm-rail-mark" aria-label="covey">
          <Marke size={24} />
          <span className="tm-rail-name">covey</span>
        </Link>
        {wide && !searchBelow && search}
        {wide && plus}
        {setupOpen && (
          <Link to="/setup" className="tm-rail-item tm-rail-setup" title={t("nav.setupPage")} aria-label={t("nav.setupPage")}>
            <NavIcon name="compass" />
            <span className="tm-rail-punkt" aria-hidden="true" />
            <span className="tm-rail-wort">{t("nav.setupPage")}</span>
          </Link>
        )}
        {team && item("live", "/", "team", t("team.workspace"), pending)}
        {team && item("team", "/team", "chat", t("conversation.title"), unread)}
        {/* The places the apps have, by the same names (#926): what the agents
            do, workflows included, and what they know, notes and skills with it. */}
        {item("tasks", "/tasks", "checklist", t("place.tasks"))}
        {item("knowledge", "/knowledge", "book", t("place.knowledge"))}
        {/* With the team surface the agent list is a view of the team, so the
            console opens on its first page of its own. */}
        {item("admin", inWorkspace(me) ? "/workspace" : team ? "/guardrails" : "/agents", "cog", t(inWorkspace(me) ? "place.settings" : "team.verwaltung"))}
        {!wide && !phone && (
          <>
            {plus}
            <span className="tm-rail-luft" />
            {!searchBelow && search}
            {person}
          </>
        )}
      </nav>
      {children}
      {wide && person}
      {phone &&
        toolsSlot &&
        createPortal(
          <>
            {search}
            {plus}
            {person}
          </>,
          toolsSlot,
        )}
      {tour && <Tour schritte={TEAM_TOUR} onEnde={() => setTour(false)} />}
    </>
  );
}
