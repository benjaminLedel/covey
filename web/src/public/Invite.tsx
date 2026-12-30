import { useEffect } from "react";
import { useQuery } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { Link, useLocation } from "react-router";
import type { Principal } from "../api";
import { Refused } from "../components/Refused";
import { forgetInvitation, keepInvitation, showInvitation, useAcceptInvitation } from "../invitations";
import { Blatt } from "./chrome";
import { usePublicLang } from "./lang";
import { pathOf } from "./routes";
import { useSignupState } from "./signupState";

/* Where the link in an invitation leads (#1026), signed in or not. It says who
   invites into what before anybody signs in, and joining is a click of its
   own: a link in a mail must not put somebody into an organisation. */
export default function Invite({ me, onJoined }: { me?: Principal; onJoined?: () => void }) {
  const { t } = useTranslation();
  const token = new URLSearchParams(useLocation().search).get("token") ?? "";
  const invitation = useQuery({
    queryKey: ["invitation", token],
    queryFn: () => showInvitation(token),
    enabled: token !== "",
    retry: false,
    staleTime: Infinity,
  });
  const i = invitation.data;
  const signedIn = !!me;
  useEffect(() => {
    if (signedIn || invitation.isError) forgetInvitation();
    else if (i) keepInvitation(token);
  }, [signedIn, i, invitation.isError, token]);

  if (token !== "" && invitation.isLoading) return null;
  if (!i) {
    return (
      <Blatt zustand="thinking">
        <div className="pub-form">
          <h2 className="pub-title">{t("invite.invalidTitle")}</h2>
          <p className="pub-lead">{t("invite.invalidText")}</p>
          <Link className="btn pub-go" to="/">
            {t("invite.toStart")}
          </Link>
        </div>
      </Blatt>
    );
  }
  return (
    <Blatt>
      <div className="pub-form">
        <h2 className="pub-title">{t("invite.pageTitle", { org: i.org_name })}</h2>
        <p className="pub-lead">
          {i.invited_by
            ? t("invite.pageText", { by: i.invited_by, org: i.org_name, role: t(`role.${i.role}`, i.role) })
            : t("invite.noticeText", { org: i.org_name, role: t(`role.${i.role}`, i.role) })}
        </p>
        {me ? <Join me={me} token={token} onJoined={onJoined ?? (() => {})} /> : <SignInFirst />}
      </div>
    </Blatt>
  );
}

function Join({ me, token, onJoined }: { me: Principal; token: string; onJoined: () => void }) {
  const { t } = useTranslation();
  const accept = useAcceptInvitation(onJoined);
  return (
    <>
      <p className="pub-lead">{t("invite.as", { email: me.Email })}</p>
      <button className="btn primary pub-go" disabled={accept.isPending} onClick={() => accept.mutate({ token })}>
        {t("invite.join")}
      </button>
      <Refused of={accept} />
      <p className="pub-alt">
        <Link to="/">{t("invite.toStart")}</Link>
      </p>
    </>
  );
}

function SignInFirst() {
  const { t } = useTranslation();
  const lang = usePublicLang();
  const { state } = useSignupState();
  return (
    <>
      {state.mode !== "off" && <p className="pub-lead">{t("invite.signInFirst")}</p>}
      <div className="pub-providers">
        <Link className="btn primary pub-go" to={pathOf("anmelden", lang)}>
          {t("public.signup.signIn")}
        </Link>
        {state.mode !== "off" && (
          <Link className="btn pub-go" to={pathOf("registrieren", lang)}>
            {t("invite.create")}
          </Link>
        )}
      </div>
    </>
  );
}
