import { useTranslation } from "react-i18next";
import { useAcceptInvitation, useDeclineInvitation, useMyInvitations } from "../invitations";
import { Refused } from "./Refused";

/* An invitation to one's own address, for whoever is here without the link:
   registering by e-mail ends in another tab than the one the link opened. */
export default function InvitationNotice({ onSwitched }: { onSwitched: () => void }) {
  const { t } = useTranslation();
  const open = useMyInvitations().data ?? [];
  const accept = useAcceptInvitation(onSwitched);
  const decline = useDeclineInvitation();
  const busy = accept.isPending || decline.isPending;
  return open.map((i) => (
    <div key={i.id} className="ws-notice" role="status">
      <span>{t("invite.noticeText", { org: i.org_name, role: t(`role.${i.role}`, i.role) })}</span>
      <button className="btn primary sm" disabled={busy} onClick={() => accept.mutate({ id: i.id })}>
        {t("invite.join")}
      </button>
      <button className="btn sm" disabled={busy} onClick={() => decline.mutate(i.id)}>
        {t("invite.decline")}
      </button>
      <Refused<unknown> of={[accept, decline]} className="text-xs w-full" />
    </div>
  ));
}
