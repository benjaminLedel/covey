import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { buildInfo } from "../api";
import { stores } from "./AppsDialog";
import { macDownload } from "./MobilePairing";
import { NavIcon } from "./navicons";

const KEY = "covey.appBanner";

/** The device this page is open on, as far as an app is offered for it. An
 *  iPad calls itself a Mac and gives itself away by its touch screen. */
export function appDevice(ua: string, touch: number): "ios" | "android" | "mac" | null {
  if (/iPhone|iPod|iPad/.test(ua)) return "ios";
  if (/Macintosh/.test(ua)) return touch > 1 ? "ios" : "mac";
  if (/Android/.test(ua)) return "android";
  return null;
}

/* Says once that covey is an app as well (#951), and only where it installs
 * without a detour. Closed, it stays closed in this browser. */
export default function AppBanner() {
  const { t } = useTranslation();
  const [closed, setClosed] = useState(() => localStorage.getItem(KEY) === "closed");
  const device = appDevice(navigator.userAgent, navigator.maxTouchPoints ?? 0);
  const build = useQuery({ queryKey: ["version"], queryFn: buildInfo, staleTime: Infinity, retry: false, enabled: device === "mac" && !closed });
  const href = device === "ios" ? stores.ios : device === "android" ? stores.android : device === "mac" && build.data ? macDownload(build.data.source) : null;
  if (closed || !href) return null;
  const close = () => {
    localStorage.setItem(KEY, "closed");
    setClosed(true);
  };
  return (
    <div className="app-banner" role="note">
      <NavIcon name={device === "mac" ? "laptop" : "phone"} />
      <span>{t("apps.bannerText")}</span>
      <a className="btn sm primary" href={href} target="_blank" rel="noreferrer" onClick={close}>
        {t("apps.bannerInstall")}
      </a>
      <button className="app-banner-zu" onClick={close} aria-label={t("apps.bannerClose")} title={t("apps.bannerClose")}>
        ✕
      </button>
    </div>
  );
}
