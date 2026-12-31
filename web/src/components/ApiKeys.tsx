import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, del, post } from "../api";
import { useMemberships } from "./OrgSwitcher";

type Scope = "full" | "handover";

type ApiKey = {
  id: string;
  name: string;
  prefix: string;
  created_at: string;
  last_used_at: string | null;
  expires_at: string | null;
  /* What the key opens: everything the seat may, or handing over tasks only. */
  scope?: Scope;
  /* The organisation the key works in. Absent from the answer that creates
     one: there it is the organisation on screen (#277). */
  org_id?: string;
  org_name?: string;
};

type CreatedKey = ApiKey & { token: string };

/* What the token card is showing: a key that was just created, or the new
   token of one that was just rotated. Same card, different first line — the
   rotated one has to say that the old token has stopped. */
type Fresh = { key: CreatedKey; rotated: boolean };

// The key list of the signed-in account. The token appears exactly once — in
// the answer that created it — so the card holds it until it is dismissed
// rather than re-fetching it, because there is nothing to re-fetch.
export default function ApiKeys() {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const locale = i18n.language === "de" ? "de-DE" : "en-US";
  const [name, setName] = useState("");
  const [days, setDays] = useState("");
  const [scope, setScope] = useState<Scope>("full");
  const [fresh, setFresh] = useState<Fresh | null>(null);
  const [rotating, setRotating] = useState<string | null>(null);
  const [copied, setCopied] = useState(false);
  const [confirming, setConfirming] = useState<string | null>(null);
  const [error, setError] = useState("");

  const keys = useQuery({ queryKey: ["api-keys"], queryFn: () => api<ApiKey[]>("/auth/api-keys") });

  /* A key is bound to the seat it was minted for, and this list spans all of
     them. Named only where it can differ: with a single seat the same
     organisation on every row is noise, and the shell's switcher draws the
     line in the same place (seats.length > 1). */
  const seats = useMemberships().data ?? [];
  const showOrg = seats.length > 1;

  const create = useMutation({
    mutationFn: () =>
      post<CreatedKey>("/auth/api-keys", {
        name: name.trim(),
        expires_in_days: days.trim() === "" ? 0 : Number(days),
        scope,
      }),
    onSuccess: (key) => {
      setFresh({ key, rotated: false });
      setCopied(false);
      setName("");
      setDays("");
      setScope("full");
      setError("");
      qc.invalidateQueries({ queryKey: ["api-keys"] });
    },
    onError: (e) => setError(String(e)),
  });

  /* Rotation keeps name, seat and lifetime and swaps the token; the old one
     stops in the same transaction (#317). The answer is a created key, so it
     goes through the same card — the one place a token is ever readable. */
  const rotate = useMutation({
    mutationFn: (id: string) => post<CreatedKey>(`/auth/api-keys/${id}/rotate`, {}),
    onSuccess: (key) => {
      setFresh({ key, rotated: true });
      setCopied(false);
      setRotating(null);
      setError("");
      qc.invalidateQueries({ queryKey: ["api-keys"] });
    },
    onError: (e) => setError(String(e)),
  });

  const revoke = useMutation({
    mutationFn: (id: string) => del<{ revoked: boolean }>(`/auth/api-keys/${id}`),
    onSuccess: () => {
      setConfirming(null);
      qc.invalidateQueries({ queryKey: ["api-keys"] });
    },
    onError: (e) => setError(String(e)),
  });

  const fmt = (iso: string) => new Date(iso).toLocaleString(locale);
  const expired = (k: ApiKey) => k.expires_at !== null && new Date(k.expires_at) < new Date();

  return (
    <section className="ps">
      <h2 className="ps-title">{t("account.apiKeys.title")}</h2>
      <p className="ps-desc">{t("account.apiKeys.intro")}</p>

      {error && <p className="danger-text text-xs mb-2">{error}</p>}

      {fresh && (
        <div className="mb-3" style={{ border: "0.5px solid var(--border)", borderRadius: 6, padding: "8px 10px" }}>
          <p className="text-xs mt-0 mb-2">
            {fresh.rotated ? t("account.apiKeys.rotated", { name: fresh.key.name }) : t("account.apiKeys.created")}
          </p>
          <pre
            className="mono text-[12px]"
            style={{ background: "var(--fill)", padding: "8px 12px", borderRadius: 10, overflowX: "auto", margin: "0 0 8px" }}
          >
{fresh.key.token}
          </pre>
          {fresh.key.scope === "handover" && (
            <>
              <p className="text-xs mt-0 mb-2">{t("account.apiKeys.connect")}</p>
              <pre
                className="mono text-[12px]"
                style={{ background: "var(--fill)", padding: "8px 12px", borderRadius: 10, overflowX: "auto", margin: "0 0 8px" }}
              >
                {`claude mcp add --transport http --scope user covey ${window.location.origin}/api/v1/mcp --header "Authorization: Bearer covey_…"`}
              </pre>
            </>
          )}
          <div className="flex gap-2">
            <button
              className="btn sm"
              type="button"
              onClick={() => {
                navigator.clipboard?.writeText(fresh.key.token);
                setCopied(true);
              }}
            >
              {copied ? t("account.apiKeys.copied") : t("account.apiKeys.copy")}
            </button>
            <button className="btn sm primary" type="button" onClick={() => setFresh(null)}>
              {t("account.apiKeys.done")}
            </button>
          </div>
        </div>
      )}

      <form
        className="flex gap-3 items-end flex-wrap mb-3"
        onSubmit={(e) => {
          e.preventDefault();
          create.mutate();
        }}
      >
        <div className="flex-1 min-w-44">
          <label>{t("account.apiKeys.name")}</label>
          <input value={name} onChange={(e) => setName(e.target.value)} placeholder={t("account.apiKeys.namePlaceholder")} maxLength={80} required />
        </div>
        <div style={{ width: 150 }}>
          <label>{t("account.apiKeys.expiry")}</label>
          <input type="number" min={0} max={3650} value={days} onChange={(e) => setDays(e.target.value)} placeholder={t("account.apiKeys.expiryNever")} />
        </div>
        <div className="min-w-44">
          <label htmlFor="api-key-scope">{t("account.apiKeys.scope")}</label>
          <select id="api-key-scope" value={scope} onChange={(e) => setScope(e.target.value as Scope)}>
            <option value="full">{t("account.apiKeys.scopeFull")}</option>
            <option value="handover">{t("account.apiKeys.scopeHandover")}</option>
          </select>
        </div>
        <button className="btn primary" disabled={create.isPending || name.trim() === ""}>
          {create.isPending ? "…" : t("account.apiKeys.create")}
        </button>
      </form>
      {scope === "handover" && <p className="muted text-xs mt-0 mb-3">{t("account.apiKeys.scopeHandoverHint")}</p>}

      {keys.data?.length === 0 && <p className="muted text-xs m-0">{t("account.apiKeys.none")}</p>}
      {(keys.data ?? []).map((k, i) => (
        <div key={k.id} className="flex flex-wrap items-center gap-3 text-xs py-2" style={{ borderTop: i > 0 ? "0.5px solid var(--border)" : "none" }}>
          <span className="font-medium">{k.name}</span>
          <span className="mono muted">{k.prefix}…</span>
          {k.scope === "handover" && <span className="chip">{t("account.apiKeys.scopeHandoverChip")}</span>}
          {showOrg && k.org_name && (
            <span className="chip" title={t("account.apiKeys.orgOnly", { org: k.org_name })}>
              {k.org_name}
            </span>
          )}
          <span className="muted">{t("account.apiKeys.createdAt", { date: fmt(k.created_at) })}</span>
          <span className="muted">
            {k.last_used_at ? t("account.apiKeys.lastUsed", { date: fmt(k.last_used_at) }) : t("account.apiKeys.neverUsed")}
          </span>
          {k.expires_at && (
            <span className={expired(k) ? "danger-text" : "muted"}>
              {expired(k) ? t("account.apiKeys.expired") : t("account.apiKeys.expiresOn", { date: fmt(k.expires_at) })}
            </span>
          )}
          <span className="spacer flex-1" />
          {rotating === k.id ? (
            <>
              <span className="muted">{t("account.apiKeys.rotateConfirm")}</span>
              <button className="btn sm primary" type="button" onClick={() => rotate.mutate(k.id)} disabled={rotate.isPending}>
                {rotate.isPending ? "…" : t("account.apiKeys.rotate")}
              </button>
              <button className="btn sm" type="button" onClick={() => setRotating(null)}>
                {t("account.apiKeys.cancel")}
              </button>
            </>
          ) : confirming === k.id ? (
            <>
              <span className="muted">{t("account.apiKeys.revokeConfirm")}</span>
              <button className="btn sm danger" type="button" onClick={() => revoke.mutate(k.id)} disabled={revoke.isPending}>
                {t("account.apiKeys.revoke")}
              </button>
            </>
          ) : (
            <>
              <button
                className="btn sm"
                type="button"
                onClick={() => {
                  setRotating(k.id);
                  setConfirming(null);
                }}
              >
                {t("account.apiKeys.rotate")}
              </button>
              <button
                className="btn sm"
                type="button"
                onClick={() => {
                  setConfirming(k.id);
                  setRotating(null);
                }}
              >
                {t("account.apiKeys.revoke")}
              </button>
            </>
          )}
        </div>
      ))}

      <p className="muted text-xs mt-3 mb-0">{t("account.apiKeys.limits")}</p>
    </section>
  );
}
