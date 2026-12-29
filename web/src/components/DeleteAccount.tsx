import { useState } from "react";
import { useMutation } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { post } from "../api";
import { Modal } from "./Modal";
import Section from "./Section";
import { useSignins } from "./Signins";

/** Deletes one's own account (#1001). It names what goes with it and asks for
 *  the password, since there is nobody who could bring it back. */
export default function DeleteAccount({ onGone = () => window.location.assign("/") }: { onGone?: () => void }) {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const [password, setPassword] = useState("");
  // An account that came through a provider has none; a sign-in just now
  // stands for it, which the server checks (#1017).
  const without = useSignins().data?.password === false;
  const leave = useMutation({
    mutationFn: () => post("/me/account/delete", { password }),
    onSuccess: onGone,
  });
  const close = () => {
    setOpen(false);
    setPassword("");
    leave.reset();
  };
  return (
    <Section
      title={t("account.deleteTitle")}
      desc={t("account.deleteText")}
      action={<button className="btn sm danger" onClick={() => setOpen(true)}>{t("account.deleteTitle")}</button>}
    >
      {open && (
        <Modal title={t("account.deleteTitle")} onClose={close} size="sm">
          <form
            onSubmit={(e) => {
              e.preventDefault();
              leave.mutate();
            }}
          >
            <p className="text-sm">{t("account.deleteText")}</p>
            {without ? (
              <p className="text-sm">{t("signin.deleteNoPassword")}</p>
            ) : (
              <>
                <label htmlFor="delete-password">{t("account.deletePassword")}</label>
                <input
                  id="delete-password"
                  type="password"
                  autoComplete="current-password"
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  required
                />
              </>
            )}
            {leave.isError && <p className="danger-text text-sm" role="alert">{(leave.error as Error).message}</p>}
            <div className="flex justify-end mt-3">
              <button className="btn danger" disabled={(!password && !without) || leave.isPending}>{t("account.deleteGo")}</button>
            </div>
          </form>
        </Modal>
      )}
    </Section>
  );
}
