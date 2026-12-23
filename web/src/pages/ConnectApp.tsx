import { useMutation } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { useLocation } from "react-router";
import { post, type Principal } from "../api";
import { appLink } from "../components/MobilePairing";
import { useMemberships } from "../components/OrgSwitcher";
import { Blatt } from "../public/chrome";

/* Where the app sends a person to connect all their organisations at once
 * (#897). The session is the badge, as for the QR code; the click here is the
 * consent, so nothing is made before it. `state` is the app's own one-time
 * value: it goes back with the code, and the app takes the pairing without a
 * second question only when it does. */
export default function ConnectApp({ me }: { me: Principal }) {
  const { t } = useTranslation();
  const state = new URLSearchParams(useLocation().search).get("state") ?? "";
  const seats = useMemberships().data;
  const connect = useMutation({
    mutationFn: async () => {
      const { code } = await post<{ code: string }>("/auth/pairings");
      return appLink(window.location.origin, code) + (state ? `&state=${encodeURIComponent(state)}` : "");
    },
    onSuccess: (link) => window.location.assign(link),
  });

  return (
    <div className="pub-shell">
      <main className="pub-main">
        <Blatt>
          <div className="pub-form">
            <h2 className="pub-title">{t("appLink.connect.title")}</h2>
            {connect.isSuccess ? (
              <>
                <p className="pub-lead">{t("appLink.connect.done")}</p>
                <a className="btn pub-go" href={connect.data}>
                  {t("appLink.connect.again")}
                </a>
              </>
            ) : (
              <>
                <p className="pub-lead">{t("appLink.connect.lead", { name: me.DisplayName })}</p>
                <ul className="pub-orgs">
                  {(Array.isArray(seats) ? seats : []).map((m) => (
                    <li key={m.org_id}>{m.org_name}</li>
                  ))}
                </ul>
                <button className="btn primary pub-go" onClick={() => connect.mutate()} disabled={connect.isPending || !seats}>
                  {t("appLink.connect.go")}
                </button>
                {connect.isError && (
                  <p className="pub-error" role="alert">
                    {(connect.error as Error).message}
                  </p>
                )}
              </>
            )}
          </div>
        </Blatt>
      </main>
    </div>
  );
}
