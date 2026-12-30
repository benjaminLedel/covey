import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { blockPerson, myBlocks, reportMessage, REPORT_REASONS, unblockPerson, type Principal, type ReportReason } from "../api";
import { Modal } from "../components/Modal";
import { NavIcon } from "../components/navicons";

/* Reporting a message and blocking a person (#1033), for both conversation
 * views. */

/** What a report is about: which message, and who wrote it. */
export type ReportTarget = { conversation: string; message: string; name: string; human: boolean };

/** The small flag at somebody else's message. */
export function ReportButton({ onClick }: { onClick: () => void }) {
  const { t } = useTranslation();
  return (
    <button className="tm-melden" onClick={onClick} aria-label={t("report.action")} title={t("report.action")}>
      <NavIcon name="flag" />
    </button>
  );
}

export function ReportDialog({ target, me, onClose }: { target: ReportTarget; me: Principal; onClose: () => void }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [reason, setReason] = useState<ReportReason | "">("");
  const [note, setNote] = useState("");
  const [block, setBlock] = useState(false);
  const send = useMutation({
    mutationFn: () => reportMessage(target.conversation, target.message, reason as ReportReason, note.trim(), block),
    onSuccess: () => {
      if (!block) return;
      qc.invalidateQueries({ queryKey: ["blocks"] });
      qc.invalidateQueries({ queryKey: ["conversation"] });
      qc.invalidateQueries({ queryKey: ["conversations"] });
    },
  });
  if (send.isSuccess) {
    return (
      <Modal
        size="sm"
        title={t("report.sentTitle")}
        onClose={onClose}
        footer={<button className="btn primary" onClick={onClose}>{t("modal.close")}</button>}
      >
        <p className="text-sm">{t(me.Personal ? "report.sentOperator" : "report.sentOrg")}</p>
      </Modal>
    );
  }
  return (
    <Modal
      size="sm"
      title={t("report.title")}
      onClose={onClose}
      footer={
        <>
          <button className="btn" onClick={onClose}>{t("team.abbrechen")}</button>
          <button className="btn primary" disabled={!reason || send.isPending} onClick={() => send.mutate()}>
            {t("report.send")}
          </button>
        </>
      }
    >
      <p className="muted text-sm">{t(me.Personal ? "report.leadOperator" : "report.leadOrg", { name: target.name })}</p>
      <fieldset className="tm-gruende">
        <legend>{t("report.why")}</legend>
        {REPORT_REASONS.map((r) => (
          <label key={r}>
            <input type="radio" name="report-reason" checked={reason === r} onChange={() => setReason(r)} />
            {t(`report.reason.${r}`)}
          </label>
        ))}
      </fieldset>
      <textarea
        rows={2}
        maxLength={1000}
        value={note}
        onChange={(e) => setNote(e.target.value)}
        aria-label={t("report.note")}
        placeholder={t("report.note")}
        style={{ width: "100%" }}
      />
      {target.human && (
        <label className="tm-auch">
          <input type="checkbox" checked={block} onChange={(e) => setBlock(e.target.checked)} />
          {t("report.alsoBlock", { name: target.name })}
        </label>
      )}
      {send.isError && <p className="danger-text text-sm" role="alert">{(send.error as Error).message}</p>}
    </Modal>
  );
}

/** Whom the person has blocked, and the two ways to change it. */
export function useBlocks() {
  const qc = useQueryClient();
  const blocks = useQuery({ queryKey: ["blocks"], queryFn: myBlocks, staleTime: 60_000 });
  const change = useMutation({
    mutationFn: ({ id, on }: { id: string; on: boolean }) => (on ? blockPerson(id) : unblockPerson(id)),
    onSettled: () => {
      qc.invalidateQueries({ queryKey: ["blocks"] });
      qc.invalidateQueries({ queryKey: ["conversation"] });
      qc.invalidateQueries({ queryKey: ["conversations"] });
    },
  });
  return { has: (id?: string) => !!id && !!blocks.data?.includes(id), change };
}
