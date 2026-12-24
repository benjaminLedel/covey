import { useTranslation } from "react-i18next";
import { Link } from "react-router";
import { usePersonal } from "../personal";
import { COMPANY_VIEWS, VIEWS } from "../places";

/* The views of a place as the page's title: Live, List, Org chart; Tasks,
 * Workflows; Pages, Notes, Skills. The words stand where a page's title
 * stands, on every one of its pages, so one moves between them without the
 * head changing shape — a view switch is the title here, not a control
 * beside it. */
export default function PlaceViews<P extends keyof typeof VIEWS>({
  place,
  view,
}: {
  place: P;
  view: (typeof VIEWS)[P][number][0];
}) {
  const { t } = useTranslation();
  const personal = usePersonal();
  const views = VIEWS[place].filter(([id]) => !personal || !COMPANY_VIEWS.includes(id));
  return (
    <nav className="tm-ansichten" aria-label={t("team.ansicht")}>
      {views.map(([id, to, label]) => (
        <Link key={id} to={to} aria-current={id === view ? "page" : undefined}>
          {t(label)}
        </Link>
      ))}
    </nav>
  );
}
