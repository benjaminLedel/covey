import { useTranslation } from "react-i18next";
import { useLocation } from "react-router";
import { areaOf } from "../../places";

/** The heading of a page of the installation: its name in the menu (#1054). */
export default function PlatformHeader() {
  const { t } = useTranslation();
  const area = areaOf(useLocation().pathname);
  return (
    <div className="flex items-baseline gap-3 mb-1">
      <h1 className="page-title">{t(area?.label ?? "platform.title")}</h1>
      <span className="muted">{t("platform.subtitle")}</span>
    </div>
  );
}
