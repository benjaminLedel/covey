import { useState, type ReactNode } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, del, put, type AgentWallet, type Approval } from "../api";
import { Modal } from "../components/Modal";

/* What an agent may spend (#983), and what it spent. The rules are the
   server's; this page sets them and shows how it went. */

export const useWallet = (agentId: string) =>
  useQuery({ queryKey: ["wallet", agentId], queryFn: () => api<AgentWallet>(`/agents/${agentId}/wallet`), retry: false });

const geld = (cent: number, currency: string, sprache: string) =>
  new Intl.NumberFormat(sprache, { style: "currency", currency }).format(cent / 100);

/** "49,90" and "49.90" as 4990; null where it is no amount. */
export function cents(s: string): number | null {
  const m = /^(\d{1,7})(?:[.,](\d{1,2}))?$/.exec(s.trim());
  if (!m) return null;
  const n = Number(m[1]) * 100 + Number((m[2] ?? "").padEnd(2, "0"));
  return n > 0 ? n : null;
}

export function WalletDialog({ agentId, name, wallet, onClose }: { agentId: string; name: string; wallet: AgentWallet["wallet"]; onClose: () => void }) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const zahl = (n?: number) =>
    n === undefined ? "" : new Intl.NumberFormat(i18n.language, { useGrouping: false, minimumFractionDigits: n % 100 ? 2 : 0 }).format(n / 100);
  const [waehrung, setWaehrung] = useState(wallet?.currency ?? "EUR");
  const [kauf, setKauf] = useState(zahl(wallet?.per_purchase));
  const [monat, setMonat] = useState(zahl(wallet?.per_month));
  const [shops, setShops] = useState((wallet?.merchants ?? []).join("\n"));
  const [fragen, setFragen] = useState(wallet?.ask ?? true);
  const liste = shops.split("\n").map((s) => s.trim()).filter(Boolean);
  const [a, b] = [cents(kauf), cents(monat)];
  const speichern = useMutation({
    mutationFn: () => put(`/agents/${agentId}/wallet`, { currency: waehrung, per_purchase: a, per_month: b, ask: fragen || !liste.length, merchants: liste }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["wallet", agentId] });
      onClose();
    },
  });
  const falsch = (kauf !== "" && a === null) || (monat !== "" && b === null);
  const bereit = a !== null && b !== null && !speichern.isPending;
  return (
    <Modal title={t("wallet.title")} onClose={onClose} size="sm">
      <form
        className="lg-form"
        autoComplete="off"
        onSubmit={(e) => {
          e.preventDefault();
          if (bereit) speichern.mutate();
        }}
      >
        <p className="tm-prof-hinweis">{t("wallet.hint", { name })}</p>
        <label>
          {t("wallet.perPurchase")}
          <input value={kauf} onChange={(e) => setKauf(e.target.value)} inputMode="decimal" autoFocus />
        </label>
        <label>
          {t("wallet.perMonth")}
          <input value={monat} onChange={(e) => setMonat(e.target.value)} inputMode="decimal" />
        </label>
        <label>
          {t("wallet.currency")}
          <select value={waehrung} onChange={(e) => setWaehrung(e.target.value)}>
            {["EUR", "USD", "GBP", "CHF"].map((c) => (
              <option key={c}>{c}</option>
            ))}
          </select>
        </label>
        <label>
          {t("wallet.merchants")}
          <textarea rows={3} value={shops} onChange={(e) => setShops(e.target.value)} placeholder="shop.example.org" autoCapitalize="none" spellCheck={false} aria-describedby="wa-shops" />
        </label>
        <p className="tm-prof-hinweis" id="wa-shops">{t("wallet.merchantsHint")}</p>
        <label className="wa-fragen">
          <input type="checkbox" checked={fragen || !liste.length} disabled={!liste.length} onChange={(e) => setFragen(e.target.checked)} />
          {t("wallet.ask")}
        </label>
        {falsch && <p className="tm-fehler">{t("wallet.invalid")}</p>}
        {speichern.error && <p className="tm-fehler">{(speichern.error as Error).message}</p>}
        <div className="lg-knoepfe">
          <button type="button" className="btn sm" onClick={onClose}>{t("modal.cancel")}</button>
          <button className="btn primary sm" disabled={!bereit}>{t("logins.save")}</button>
        </div>
      </form>
    </Modal>
  );
}

export function WalletInhalt({ agentId, name, daten, offen, onOffen, entfernen }: {
  agentId: string;
  name: string;
  daten: AgentWallet;
  offen: boolean;
  onOffen: (auf: boolean) => void;
  entfernen: (key: string, tun: () => void) => ReactNode;
}) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const [alle, setAlle] = useState(false);
  const weg = useMutation({
    mutationFn: () => del(`/agents/${agentId}/wallet`),
    onSettled: () => qc.invalidateQueries({ queryKey: ["wallet", agentId] }),
  });
  const w = daten.wallet;
  const g = (n: number, c: string) => geld(n, c, i18n.language);
  const kaeufe = alle ? daten.purchases : daten.purchases.slice(0, 5);
  return (
    <>
      {w ? (
        <div className="tm-sekt-liste">
          <div className="tm-sekt-zeile">
            <span>
              {daten.may_change ? (
                <button className="tm-sekt-titel" onClick={() => onOffen(true)}>{t("wallet.used", { used: g(daten.used, w.currency), limit: g(w.per_month, w.currency) })}</button>
              ) : (
                <b>{t("wallet.used", { used: g(daten.used, w.currency), limit: g(w.per_month, w.currency) })}</b>
              )}
              <small>
                {[
                  t("wallet.upTo", { amount: g(w.per_purchase, w.currency) }),
                  t(w.ask ? "wallet.asks" : "wallet.asksNot"),
                  w.merchants.length ? w.merchants.join(", ") : t("wallet.anywhere"),
                ].join(" · ")}
              </small>
              <progress className="wa-stand" max={w.per_month} value={Math.min(daten.used, w.per_month)} aria-hidden />
            </span>
            {daten.may_change && entfernen("wallet", () => weg.mutate())}
          </div>
        </div>
      ) : (
        <p className="tm-prof-hinweis">{t(daten.may_change ? "wallet.empty" : "wallet.emptyOther", { name })}</p>
      )}
      {daten.trial && w && <p className="tm-prof-hinweis">{t("wallet.trial")}</p>}
      {weg.error && <p className="tm-fehler">{(weg.error as Error).message}</p>}
      {kaeufe.length > 0 && (
        <>
          <h4 className="lg-bei">{t("wallet.statement")}</h4>
          <div className="tm-sekt-liste">
            {kaeufe.map((k) => (
              <div key={k.id} className="tm-sekt-zeile">
                <span>
                  <b>{k.purpose}</b>
                  <small>
                    {[k.site, new Date(k.at).toLocaleDateString(i18n.language, { dateStyle: "medium" }), t(`wallet.status.${k.status}`), k.last4 && `…${k.last4}`].filter(Boolean).join(" · ")}
                  </small>
                </span>
                <span className="wa-betrag">{g(k.amount, k.currency)}</span>
              </div>
            ))}
          </div>
          {!alle && daten.purchases.length > kaeufe.length && (
            <button className="tm-prof-link" onClick={() => setAlle(true)}>{t("wallet.all")}</button>
          )}
        </>
      )}
      {offen && <WalletDialog agentId={agentId} name={name} wallet={w} onClose={() => onOffen(false)} />}
    </>
  );
}

/* An approval that is a purchase says so, with the shop and the amount. */

type Kauf = { site: string; amount: string; currency: string; purpose: string };

export function kaufVon(a?: Approval): Kauf | null {
  const p = a?.params as Partial<Kauf> | null | undefined;
  return a?.action === "browser:pay" && p?.site && p.amount && p.currency ? (p as Kauf) : null;
}

export function kaufBetrag(k: Kauf, sprache: string): string {
  try {
    return geld(Math.round(Number(k.amount) * 100), k.currency, sprache);
  } catch {
    return `${k.amount} ${k.currency}`;
  }
}

export function KaufAnsicht({ kauf, name }: { kauf: Kauf; name: string }) {
  const { t, i18n } = useTranslation();
  return (
    <>
      <dl className="wa-kauf">
        <dt>{t("wallet.amount")}</dt>
        <dd><b>{kaufBetrag(kauf, i18n.language)}</b></dd>
        <dt>{t("wallet.shop")}</dt>
        <dd>{kauf.site}</dd>
        <dt>{t("wallet.purpose", { name })}</dt>
        <dd>{kauf.purpose}</dd>
      </dl>
      <p className="muted text-xs mb-2">{t("wallet.cardHint")}</p>
    </>
  );
}
