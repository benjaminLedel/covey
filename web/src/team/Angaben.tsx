import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { api, del, post, put, type MyDetails } from "../api";
import { Modal } from "../components/Modal";
import Section from "../components/Section";

/* A person's own details (#962). An agent fills them into a form for whoever
   gave it the task, once they agreed to it for the site. */

const HOLEN = { queryKey: ["details"], queryFn: () => api<MyDetails>("/me/details") };

/* These are the person's own, so their browser may help here. */
const AUTO: Record<string, string> = {
  first_name: "given-name", last_name: "family-name", company: "organization", street: "street-address",
  postal_code: "postal-code", city: "address-level2", country: "country-name", phone: "tel", email: "email", birth_date: "bday",
};
const ART: Record<string, string> = { phone: "tel", email: "email", birth_date: "date" };

type Werte = Record<string, string>;

function Felder({ felder, werte, setWert }: { felder: string[]; werte: Werte; setWert: (feld: string, wert: string) => void }) {
  const { t } = useTranslation();
  return felder.map((f) => (
    <label key={f}>
      {t(`details.field.${f}`, f)}
      <input type={ART[f] ?? "text"} autoComplete={AUTO[f]} maxLength={200} value={werte[f] ?? ""} onChange={(e) => setWert(f, e.target.value)} />
    </label>
  ));
}

/** The answer to an agent whose form wants details: the site, the fields, and
 *  whether once or always. `wish` is "site/field,field". */
export function AngabenDialog({ agentId, name, taskId, wish, onClose }: {
  agentId: string;
  name: string;
  taskId: string;
  wish: string;
  onClose: () => void;
}) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [site, felder] = [wish.split("/")[0], (wish.split("/")[1] ?? "").split(",").filter(Boolean)];
  const meine = useQuery(HOLEN);
  const [neu, setNeu] = useState<Werte>({});
  const werte: Werte = Object.fromEntries(felder.map((f) => [f, neu[f] ?? meine.data?.details[f] ?? ""]));
  const freigeben = useMutation({
    mutationFn: (always: boolean) =>
      post(`/tasks/${taskId}/details`, { always, details: Object.fromEntries(Object.entries(werte).filter(([, w]) => w.trim())) }),
    onSuccess: () => {
      for (const key of [["thread", agentId], ["backlog", agentId], ["conversation"], ["details"]]) qc.invalidateQueries({ queryKey: key });
      onClose();
    },
  });
  const fehler = (freigeben.error ?? meine.error) as Error | null;
  const bereit = meine.isSuccess && Object.values(werte).some((w) => w.trim()) && !freigeben.isPending;
  return (
    <Modal title={t("details.forSite", { site })} onClose={onClose} size="sm">
      <form
        className="lg-form"
        onSubmit={(e) => {
          e.preventDefault();
          if (bereit) freigeben.mutate(false);
        }}
      >
        <p className="tm-prof-hinweis">{t("details.hint", { name })}</p>
        <Felder felder={felder} werte={werte} setWert={(f, w) => setNeu((n) => ({ ...n, [f]: w }))} />
        <p className="tm-prof-hinweis">{t("details.leftOut")}</p>
        {fehler && <p className="tm-fehler" role="alert">{fehler.message}</p>}
        <div className="lg-knoepfe">
          <button type="button" className="btn sm" disabled={!bereit} onClick={() => freigeben.mutate(true)}>{t("details.always")}</button>
          <button className="btn primary sm" disabled={!bereit}>{t("details.once")}</button>
        </div>
      </form>
    </Modal>
  );
}

/** In the account settings: what is stored, and what was allowed for good. */
export function MeineAngaben() {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const meine = useQuery(HOLEN);
  const [neu, setNeu] = useState<Werte>({});
  const danach = () => qc.invalidateQueries({ queryKey: HOLEN.queryKey });
  const speichern = useMutation({
    mutationFn: () => put("/me/details", { ...meine.data!.details, ...neu }),
    onSuccess: async () => {
      await danach();
      setNeu({});
    },
  });
  const zuruecknehmen = useMutation({ mutationFn: (id: string) => del(`/me/details/consents/${id}`), onSettled: danach });
  const fehler = (meine.error ?? speichern.error ?? zuruecknehmen.error) as Error | null;
  const erlaubt = meine.data?.consents ?? [];
  const geaendert = Object.entries(neu).some(([f, w]) => w !== (meine.data?.details[f] ?? ""));
  return (
    <Section title={t("details.title")} desc={t("details.desc")}>
      {fehler && <p className="tm-fehler" role="alert">{fehler.message}</p>}
      {meine.data && (
        <form
          className="field-grid two"
          onSubmit={(e) => {
            e.preventDefault();
            if (geaendert) speichern.mutate();
          }}
        >
          <Felder felder={meine.data.fields} werte={{ ...meine.data.details, ...neu }} setWert={(f, w) => setNeu((n) => ({ ...n, [f]: w }))} />
          <div className="field-wide flex justify-end items-center gap-3">
            {speichern.isSuccess && !geaendert && <span className="muted text-sm" role="status">{t("details.saved")}</span>}
            <button className="btn primary" disabled={!geaendert || speichern.isPending}>{t("details.save")}</button>
          </div>
        </form>
      )}
      {erlaubt.length > 0 && (
        <div className="ps-rows" role="group" aria-label={t("details.allowed")}>
          <p className="ps-hint">{t("details.allowed")}</p>
          {erlaubt.map((c) => (
            <div key={c.id} className="ps-row wide">
              <span className="ps-value">
                <span>{t("details.allowedHint", { name: c.agent, site: c.site })}</span>
                <span className="ps-hint">{c.fields.map((f) => t(`details.field.${f}`, f)).join(", ")}</span>
              </span>
              <button className="btn sm" disabled={zuruecknehmen.isPending} onClick={() => zuruecknehmen.mutate(c.id)}>
                {t("details.withdraw")}
              </button>
            </div>
          ))}
        </div>
      )}
    </Section>
  );
}
