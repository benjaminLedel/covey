import { useState } from "react";
import { createPortal } from "react-dom";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { NavLink } from "react-router";
import { buildInfo, photoUrl, post, type Membership, type Principal } from "../api";
import { useMemberships, useSeatName, useSwitchOrg } from "./OrgSwitcher";
import { NavIcon, initials } from "./navicons";
import GitHubLink from "./GitHubLink";
import AppsDialog from "./AppsDialog";
import { LEVELS, setLevel, useLevel } from "../level";

/* Who is signed in, and behind it everything one needs rarely: the profile,
 * switching the organisation, the apps, help, signing out. The app has the same
 * menu in the same order, without the apps (mobile/lib/screens/person_menu.dart).
 *
 * One component for both shells and all widths: a row at the foot of the
 * sidebar, or only the avatar in the icon rail and in the phone's top bar.
 * Either opens the same menu, with the profile as its first entry.
 */
export default function ShellFoot({
  me,
  onLogout,
  onHelp,
  onTour,
  row = false,
}: {
  me: Principal;
  onLogout: () => void;
  /** Öffnet die Hilfe-Schublade, die die Schale selbst hält. */
  onHelp: () => void;
  /** Starts the tour again (#402); only where there is one to start. */
  onTour?: () => void;
  /** With name and organisation beside the avatar (the wide sidebar). */
  row?: boolean;
}) {
  const { t } = useTranslation();
  const [userMenu, setUserMenu] = useState(false);
  const [apps, setApps] = useState(false);
  const level = useLevel();
  const memberships = useMemberships();
  const seats = memberships.data ?? [];
  const switchOrg = useSwitchOrg(onLogout);
  const seatName = useSeatName();
  /* The row names the organisation always, so a list of one is read too. */
  const seat = Array.isArray(seats) ? seats.find((m) => m.org_id === me.OrgID) : undefined;
  /* In the menu the organisation is only worth naming where there is more
     than one to be in. */
  const activeOrg = seats.length > 1 ? seat : undefined;
  const build = useQuery({ queryKey: ["version"], queryFn: buildInfo, staleTime: Infinity, retry: false });

  const logout = async () => {
    await post("/auth/logout");
    onLogout();
  };

  const avatar = me.PhotoID ? (
    <img className="avatar avatar-foto" src={photoUrl(me.ID, me.PhotoID)} alt="" />
  ) : (
    <span className="avatar">{initials(me.DisplayName)}</span>
  );

  const seatRow = (m: Membership) => {
    const active = m.org_id === me.OrgID;
    return (
      <button
        key={m.org_id}
        className={active ? "on" : undefined}
        onClick={() => { setUserMenu(false); switchOrg.mutate(m.org_id); }}
        disabled={active || switchOrg.isPending}
        aria-current={active ? "true" : undefined}
      >
        <NavIcon name={active ? "check" : m.personal ? "user" : "box"} />
        <span className="truncate">{seatName(m)}</span>
      </button>
    );
  };

  return (
    <div className={`side-foot${row ? "" : " compact"}`}>
  <div className="suser-row">
    <button
      className={`${row ? "foot-zeile" : "rail-avatar"}${userMenu ? " open" : ""}`}
      data-tour="person"
      onClick={() => setUserMenu((v) => !v)}
      title={`${me.DisplayName} — ${t("nav.userMenu")}`}
      aria-label={`${me.DisplayName} — ${t("nav.userMenu")}`}
      aria-expanded={userMenu}
    >
      {avatar}
      {row && (
        <span className="min-w-0">
          <span className="nm truncate block">{me.DisplayName}</span>
          <span className="rl truncate block">{seat ? seatName(seat) : me.Personal ? t("personal.title") : t(`role.${me.Role}`, me.Role)}</span>
        </span>
      )}
    </button>
    {userMenu && (
      <>
        <div className="foot-menu-backdrop" onClick={() => setUserMenu(false)} />
        <div className="foot-menu">
          <NavLink to="/profile" className="foot-menu-person" onClick={() => setUserMenu(false)}>
            {avatar}
            <span className="min-w-0">
              <span className="nm truncate block">{me.DisplayName}</span>
              <span className="rl block truncate">
                {me.Personal && activeOrg ? seatName(activeOrg) : t(`role.${me.Role}`, me.Role)}
                {!me.Personal && activeOrg && ` · ${seatName(activeOrg)}`}
              </span>
            </span>
          </NavLink>
          <div className="sep" />
          {seats.length > 1 && (
            <>
              <div className="foot-menu-sec">{t("nav.orgSwitch")}</div>
              {seats.filter((m) => !m.personal).map(seatRow)}
              <div className="sep" />
              {/* One's own workspace is no organisation among others, so it
                  stands by itself. */}
              {seats.some((m) => m.personal) && (
                <>
                  {seats.filter((m) => m.personal).map(seatRow)}
                  <div className="sep" />
                </>
              )}
            </>
          )}
          {/* How much of an agent's work is shown (#864): a choice one
              changes while working, so it stands in the menu itself. */}
          <div className="foot-menu-sec" id="foot-level">{t("level.label")}</div>
          <div className="foot-menu-stufen" role="radiogroup" aria-labelledby="foot-level">
            {LEVELS.map((l) => (
              <button
                key={l}
                role="radio"
                aria-checked={level === l}
                className={level === l ? "on" : undefined}
                title={t(`level.${l}Text`)}
                onClick={() => setLevel(l)}
              >
                {t(`level.${l}`)}
              </button>
            ))}
          </div>
          <div className="sep" />
          <NavLink to="/profile" className="foot-menu-link" onClick={() => setUserMenu(false)}>
            <NavIcon name="cog" />
            {t("nav.profile")}
          </NavLink>
          <button onClick={() => { setUserMenu(false); setApps(true); }}>
            <NavIcon name="phone" />
            {t("nav.apps")}
          </button>
          <div className="sep" />
          <button onClick={() => { setUserMenu(false); onHelp(); }}>
            <NavIcon name="help" />
            <span>{t("nav.helpShort")}</span>
            <kbd aria-hidden="true">?</kbd>
          </button>
          {onTour && (
            <button onClick={() => { setUserMenu(false); onTour(); }}>
              <NavIcon name="compass" />
              {t("tour.titel")}
            </button>
          )}
          <GitHubLink url={build.data?.source} variant="menu" />
          <div className="sep" />
          <button className="danger" onClick={logout}>
            <NavIcon name="logout" />
            {t("nav.logout")}
          </button>
        </div>
      </>
    )}
      </div>
      {apps && createPortal(<AppsDialog onClose={() => setApps(false)} />, document.body)}
    </div>
  );
}
