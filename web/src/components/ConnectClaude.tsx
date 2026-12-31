import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { post } from "../api";
import Section from "./Section";

/* The one line that connects Claude Code (#1038), the key in it. The key opens
   nothing but handing over tasks, which is why it may stand in a command. */
export const connectLine = (token: string) =>
  `claude mcp add --transport http --scope user covey ${window.location.origin}/api/v1/mcp --header "Authorization: Bearer ${token}"`;

export default function ConnectClaude() {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [line, setLine] = useState("");
  const [copied, setCopied] = useState(false);

  const connect = useMutation({
    mutationFn: () => post<{ token: string }>("/auth/api-keys", { name: "Claude Code", scope: "handover" }),
    onSuccess: (key) => {
      setLine(connectLine(key.token));
      setCopied(false);
      qc.invalidateQueries({ queryKey: ["api-keys"] });
    },
  });

  return (
    <Section
      title={t("account.claude.title")}
      desc={t("account.claude.desc")}
      action={
        !line && (
          <button className="btn sm" type="button" onClick={() => connect.mutate()} disabled={connect.isPending}>
            {connect.isPending ? "…" : t("account.claude.connect")}
          </button>
        )
      }
    >
      {connect.error && <p className="danger-text text-xs mt-2 mb-0">{String(connect.error)}</p>}
      {line && (
        <div className="mt-2">
          <p className="text-xs mt-0 mb-2">{t("account.claude.paste")}</p>
          <pre
            className="mono text-[12px]"
            style={{ background: "var(--fill)", padding: "8px 12px", borderRadius: 10, whiteSpace: "pre-wrap", overflowWrap: "anywhere", margin: "0 0 8px" }}
          >
            {line}
          </pre>
          <div className="flex gap-2">
            <button
              className="btn sm primary"
              type="button"
              onClick={() => {
                navigator.clipboard?.writeText(line);
                setCopied(true);
              }}
            >
              {copied ? t("account.apiKeys.copied") : t("account.apiKeys.copy")}
            </button>
            <button className="btn sm" type="button" onClick={() => setLine("")}>
              {t("account.apiKeys.done")}
            </button>
          </div>
          <p className="muted text-xs mt-2 mb-0">{t("account.claude.note")}</p>
        </div>
      )}
    </Section>
  );
}
