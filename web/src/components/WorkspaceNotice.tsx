import { useTranslation } from "react-i18next";
import { useLocation } from "react-router";
import { useMutation } from "@tanstack/react-query";
import { del, type Principal } from "../api";
import { useWorkspace } from "../personal";
import { inWorkspace } from "../places";
import { useMemberships, useSwitchOrg } from "./OrgSwitcher";
import { Refused } from "./Refused";

/* Two things somebody in a workspace has to know wherever they are: that the
 * agents wait because nothing may be spent, and that this is not one's own. */
export default function WorkspaceNotice(props: { me: Principal; onLeave: () => void }) {
  return inWorkspace(props.me) ? <Notice {...props} /> : null;
}

function Notice({ me, onLeave }: { me: Principal; onLeave: () => void }) {
  const { t, i18n } = useTranslation();
  const space = useWorkspace(me).data;
  const seats = useMemberships().data ?? [];
  const switchOrg = useSwitchOrg(onLeave);
  /* The workspace's own page says it where the consumption stands. */
  const onPage = useLocation().pathname === "/workspace";
  const home = seats.find((m) => !m.inspecting);
  const leave = useMutation({
    mutationFn: async () => {
      if (home) await switchOrg.mutateAsync(home.org_id);
      await del(`/platform/workspaces/${me.OrgID}/inspection`);
    },
  });
  if (!space) return null;
  if (me.Inspecting) {
    return (
      <div className="ws-notice" role="status">
        <span>{t("personal.inspecting", { owner: space.owner })}</span>
        <button className="btn sm" disabled={leave.isPending || !home} onClick={() => leave.mutate()}>
          {t("personal.leave")}
        </button>
        <Refused of={leave} className="text-xs w-full" />
      </div>
    );
  }
  if (space.open || onPage) return null;
  const used = space.connected && space.limit_usd > 0;
  return (
    <div className="ws-notice" role="status">
      <span>
        {used
          ? t(space.full ? "personal.allUsedUp" : "personal.usedUp", {
              date: new Date(space.renews_at).toLocaleDateString(i18n.language, { day: "numeric", month: "long" }),
            })
          : t(space.connected ? "personal.notOpen" : "personal.notConnected")}
      </span>
    </div>
  );
}
