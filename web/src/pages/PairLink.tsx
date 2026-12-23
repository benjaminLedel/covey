import { useTranslation } from "react-i18next";
import { useLocation } from "react-router";
import { Blatt } from "../public/chrome";
import { appLink } from "../components/MobilePairing";

/* Where the pairing link lands when no app took it (#333).
 *
 * On a phone with the app installed, app.covey.work/pair?code=… never reaches
 * the browser — iOS and Android hand it to the app. Everything else ends up
 * here: a self-hosted instance (whose host the app does not claim), a phone
 * without the app, a desktop. The page hands the same code on through the
 * app's own scheme, and it works signed in or not: the code is the badge. */
export default function PairLink() {
  const { t } = useTranslation();
  const { search } = useLocation();
  const code = new URLSearchParams(search).get("code") ?? "";
  const valid = code.startsWith("coveypair_");
  const host = window.location.host;

  return (
    <div className="pub-shell">
      <main className="pub-main">
        <Blatt>
          <div className="pub-form">
            <h2 className="pub-title">{t("appLink.title")}</h2>
            {valid ? (
              <>
                <p className="pub-lead">{t("appLink.lead", { host })}</p>
                <a className="btn primary pub-go" href={appLink(window.location.origin, code)}>
                  {t("appLink.open")}
                </a>
                <p className="pub-hint">{t("appLink.noApp")}</p>
              </>
            ) : (
              <p className="pub-lead">{t("appLink.missing")}</p>
            )}
          </div>
        </Blatt>
      </main>
    </div>
  );
}
