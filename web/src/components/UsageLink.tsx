import { useTranslation } from "react-i18next";
import { Link } from "react-router";
import type { Principal } from "../api";
import { usedPercent, useWorkspace } from "../personal";
import Section from "./Section";

/* The way from one's own settings to what the personal workspace has used. */
export default function UsageLink({ me }: { me: Principal }) {
  const { t, i18n } = useTranslation();
  const space = useWorkspace(me).data;
  if (!space) return null;
  return (
    <Section
      title={t("personal.usage")}
      action={
        <Link to="/workspace" className="btn sm">
          {t("personal.toUsage")}
        </Link>
      }
    >
      <p className="text-sm">
        {space.connected && space.limit_usd > 0
          ? t("personal.spent", {
              percent: usedPercent(space),
              date: new Date(space.renews_at).toLocaleDateString(i18n.language, { day: "numeric", month: "long" }),
            })
          : t(space.connected ? "personal.notOpen" : "personal.notConnected")}
      </p>
    </Section>
  );
}
