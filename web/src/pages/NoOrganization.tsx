import { useTranslation } from "react-i18next";
import { post, type Principal } from "../api";
import InvitationNotice from "../components/InvitationNotice";
import { useMemberships, useSeatName, useSwitchOrg } from "../components/OrgSwitcher";
import { Blatt } from "../public/chrome";

/* Signed in, but without an organisation.

   This state could not exist before: signing in WAS the membership. Since
   sign-in is tied to the account (FR-002, P1), self-registration creates an
   account before any organisation knows about it.

   The page says exactly that and nothing beyond it. Joining and founding
   come as their own step (P5); until then a button that promises both would
   be a pledge nobody redeems.

   One case does have somewhere to go (#262): the account holds seats, but the
   session has none active — the operator added a seat after this sign-in, or
   removed the last one the session was working from. Then the page offers
   those seats instead of the explanation. */
export default function NoOrganization({ me, onLogout }: { me: Principal; onLogout: () => void }) {
  const { t } = useTranslation();
  const memberships = useMemberships();
  const switchOrg = useSwitchOrg(onLogout);
  const seatName = useSeatName();
  const seats = memberships.data ?? [];

  const abmelden = async () => {
    await post("/auth/logout");
    onLogout();
  };

  return (
    <div className="pub-shell">
      <main className="pub-main">
        <Blatt zustand="sleeping">
          <div className="pub-form">
            <h2 className="pub-title">{t("noOrg.title")}</h2>
            <InvitationNotice onSwitched={onLogout} />
            {seats.length > 0 ? (
              <>
                <p className="pub-lead">{t("noOrg.pick")}</p>
                {seats.map((m) => (
                  <button
                    key={m.org_id}
                    className="btn primary pub-go"
                    onClick={() => switchOrg.mutate(m.org_id)}
                    disabled={switchOrg.isPending}
                  >
                    {seatName(m)}
                  </button>
                ))}
              </>
            ) : (
              <p className="pub-lead">{t("noOrg.text", { email: me.Email })}</p>
            )}
            <button className="btn pub-go" onClick={abmelden}>
              {t("noOrg.signOut")}
            </button>
          </div>
        </Blatt>
      </main>
    </div>
  );
}
