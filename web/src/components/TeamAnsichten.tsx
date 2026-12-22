import { useTranslation } from "react-i18next";
import { Link } from "react-router";

/* The team's three views as the page's title: Live, the list, the org chart.
 * The words stand where a page's title stands, on all three pages, so one
 * moves between them without the head changing shape — a view switch is the
 * title here, not a control beside it. */
export default function TeamAnsichten({ aktuell }: { aktuell: "live" | "liste" | "org" }) {
  const { t } = useTranslation();
  const wort = (id: typeof aktuell, ziel: string, text: string) => (
    <Link to={ziel} aria-current={id === aktuell ? "page" : undefined}>
      {text}
    </Link>
  );
  return (
    <nav className="tm-ansichten" aria-label={t("team.ansicht")}>
      {wort("live", "/", t("team.ansichtLive"))}
      {wort("liste", "/agents", t("team.ansichtListe"))}
      {wort("org", "/org", t("nav.org"))}
    </nav>
  );
}
