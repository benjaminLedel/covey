import { useState, type ReactNode } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, put, type Agent } from "../api";
import { ConfirmDialog } from "../components/Modal";
import { NavIcon } from "../components/navicons";

/* An agent that works on somebody's own computer (#885). It is put there in
   the desktop app, which alone can hand it folders; the browser says where it
   works and whether that computer is on, and can bring it back. */

type Host = { computer: { id: string; name: string; connected: boolean } | null; mine?: boolean };

const hostKey = (id: string) => ["agent-host", id];

export function useHost(agentId: string | undefined, enabled = true) {
  return useQuery({
    queryKey: hostKey(agentId ?? ""),
    queryFn: () => api<Host>(`/agents/${agentId}/host`),
    enabled: enabled && !!agentId,
    retry: false,
    /* A laptop is closed without saying so. */
    refetchInterval: 45_000,
  });
}

/** The value beside "runs on", with the way back for whoever is responsible. */
export function AufRechner({ agentId, name, host, darf }: { agentId: string; name: string; host: Host; darf: boolean }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [fragt, setFragt] = useState(false);
  const zurueck = useMutation({
    mutationFn: () => put<Host>(`/agents/${agentId}/host`, { computer_id: null }),
    onSuccess: () => {
      setFragt(false);
      void qc.invalidateQueries({ queryKey: hostKey(agentId) });
      void qc.invalidateQueries({ queryKey: ["placement", agentId] });
    },
  });
  const rechner = host.computer;
  if (!rechner) return null;
  return (
    <span className="tm-rechner-wo">
      {t(host.mine ? "computer.mine" : "computer.someones", { computer: rechner.name })}
      {darf && (
        <button type="button" className="tm-prof-link leise tm-rechner-zurueck" onClick={() => setFragt(true)}>
          {t("computer.toCloud")}
        </button>
      )}
      {fragt && (
        <ConfirmDialog
          title={t("computer.moveTitle", { name })}
          confirmLabel={t("computer.toCloud")}
          danger={false}
          pending={zurueck.isPending}
          onConfirm={() => zurueck.mutate()}
          onClose={() => setFragt(false)}
        >
          <p>{t("computer.moveAway", { name, computer: rechner.name })}</p>
          {zurueck.isError && <p role="alert" style={{ color: "var(--text-danger)" }}>{(zurueck.error as Error).message}</p>}
        </ConfirmDialog>
      )}
    </span>
  );
}

/** An agent's face, with a laptop at its foot where the agent works on
    somebody's computer (#905): it stops when that one is closed. */
export function MitRechner({ host, children }: { host: Agent["host"]; children: ReactNode }) {
  const { t } = useTranslation();
  if (!host) return <>{children}</>;
  const wort = t(host.connected ? "computer.mark" : "computer.markOff", { computer: host.name });
  return (
    <span className="mit-rechner">
      {children}
      <span className={`rechner-marke${host.connected ? "" : " aus"}`} role="img" aria-label={wort} title={wort}>
        <NavIcon name="laptop" />
      </span>
    </span>
  );
}

/** The line under the head of a conversation. */
export function RechnerZeile({ agentId, name }: { agentId: string; name: string }) {
  const { t } = useTranslation();
  const rechner = useHost(agentId).data?.computer;
  if (!rechner) return null;
  return (
    <p className={`tm-rechner${rechner.connected ? "" : " aus"}`} role="status">
      <NavIcon name="laptop" />
      <span>{t(rechner.connected ? "computer.lineOn" : "computer.lineOff", { name, computer: rechner.name })}</span>
    </p>
  );
}
