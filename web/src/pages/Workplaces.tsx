import { useConfigClosed } from "../components/ConfigSource";
import { useState } from "react";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { Link } from "react-router";
import { useTranslation } from "react-i18next";
import {
  api,
  post,
  createWorkplace,
  deleteWorkplace,
  listServiceImages,
  addServiceImage,
  deleteServiceImage,
  type Principal,
  type Workplace,
  type WorkplaceProvides,
} from "../api";
import { ConfirmDialog } from "../components/Modal";
import { fmtBytes, fmtDelta } from "../format";
import { Refused } from "../components/Refused";

/* The workplaces — the same view that exists for target systems, for the
   other thing an organisation attaches: the image in which an agent
   works.

   She has only ever seen them as a row in a dropdown on the agent, and that
   answers none of the questions you ask of a workplace: which image is this,
   where does it come from, does it live here, and how many colleagues work
   in it. Four answers that only work together. */

const darfHolen = (role: string) => role === "org_admin" || role === "security";

/* The digest is the pin and therefore sixty characters long. Shown is the
   start: enough to compare two instances, short enough to stand in one
   line. In full it stands in the title. */
function kurzerDigest(image: string): string {
  const i = image.indexOf("@sha256:");
  if (i < 0) return "";
  return image.slice(i + 8, i + 20);
}

function Zeile({ w, me }: { w: Workplace; me: Principal }) {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [confirm, setConfirm] = useState(false);
  const loeschen = useMutation({
    mutationFn: () => deleteWorkplace(w.name),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["workplaces"] }),
  });
  const holen = useMutation({
    mutationFn: () => post<{ image: string; problems?: string[] }>(`/workplaces/${w.name}/pull`),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["workplaces"] }),
  });
  const probleme = holen.data?.problems ?? [];

  return (
    <div className="card mb-3">
      <div className="flex items-baseline gap-2 flex-wrap">
        <h2 className="text-sm" style={{ fontWeight: 600 }}>
          {w.label}
        </h2>
        {w.default && <span className="pill">{t("workplaces.default")}</span>}
        {/* "Present" is answered by the runner, not the control plane: an
            image sits where the sandbox starts. When the answer is missing,
            nobody could have been asked — that is something else than
            "absent" and therefore also reads differently. */}
        {w.available === true && <span className="pill ok">{t("workplaces.present")}</span>}
        {w.available === false && <span className="pill">{t("workplaces.absent")}</span>}
        <span className="muted text-xs ml-auto">
          {w.agents?.length ? (
            <>
              {t("workplaces.worksHere")}{" "}
              {w.agents.map((a, i) => (
                <span key={a.id}>
                  {i > 0 && ", "}
                  <Link to={`/agents/${a.id}`}>{a.display_name}</Link>
                </span>
              ))}
            </>
          ) : (
            t("workplaces.nobody")
          )}
        </span>
      </div>

      {/* And which of them still stands in the old image. Nothing here
          restarts anything: pulling the sandbox out from under a running agent
          is worse than an old digest. The decision stays with a person, who was
          only missing the information (#217). */}
      {w.stale?.length ? (
        <p className="text-xs mb-2" style={{ color: "var(--warning, #b45309)" }}>
          {t("workplaces.stale", { agents: w.stale.map((a) => a.display_name).join(", ") })}
        </p>
      ) : null}

      <p className="muted text-xs mb-2" style={{ maxWidth: 720 }}>
        {w.description}
      </p>

      {/* What is in it — the same information the agent reads in its sandbox.
          "Which workplace do I give it" was otherwise only answered by reading
          a Dockerfile. */}
      {w.provides && <Enthaelt provides={w.provides} />}

      <div className="text-xs flex flex-col gap-1" style={{ maxWidth: 720 }}>
        <div className="flex items-baseline gap-2 flex-wrap">
          <span className="muted">{t("workplaces.image")}</span>
          {/* The tag is the name under which the image was published — the one
              you compare against a release note. The digest beside it is what
              actually starts. */}
          <span className="mono">{w.tag || w.image}</span>
          {kurzerDigest(w.image) && (
            <span className="muted mono" title={w.image}>
              @{kurzerDigest(w.image)}…
            </span>
          )}
          {w.platforms?.length ? <span className="muted">· {w.platforms.join(", ")}</span> : null}
        </div>
        {/* What the pull last cost. Choosing a workplace used to be a choice
            without a price tag — and on the first start on a fresh host this
            is exactly the longest wait there is. */}
        {w.last_pull && (
          <div className="muted">
            {t("workplaces.lastPull", {
              size: fmtBytes(w.last_pull.bytes ?? 0),
              time: fmtDelta(w.last_pull.ms ?? 0),
            })}
          </div>
        )}
        <div>
          <span className="muted">
            {w.source ? t(`workplaces.source.${w.source}`) : ""}
          </span>
        </div>
      </div>

      {w.available === false && (
        <div className="flex items-center gap-2 mt-3">
          {/* Only pull what can actually be pulled. A self-built image
              carries a name no registry knows — there the build is the answer,
              and it stands next to it. */}
          {w.image.includes("/") ? (
            <>
              <button
                className="btn sm"
                disabled={!darfHolen(me.Role) || holen.isPending}
                onClick={() => holen.mutate()}
              >
                {holen.isPending ? t("workplaces.pulling") : t("workplaces.pull")}
              </button>
              <span className="muted text-xs">{t("workplaces.pullHint")}</span>
            </>
          ) : (
            <span className="muted text-xs">
              {t("workplaces.buildHint", { build: w.build })}
            </span>
          )}
        </div>
      )}
      {holen.isError && (
        <p className="danger-text text-xs mt-2">{(holen.error as Error).message}</p>
      )}
      {holen.isSuccess && probleme.length === 0 && (
        <p className="muted text-xs mt-2">{t("workplaces.pulled")}</p>
      )}
      {probleme.map((p, i) => (
        <p key={i} className="warn-text text-xs mt-2">
          {p}
        </p>
      ))}
      {w.kind === "own" && darfHolen(me.Role) && (
        <>
          <button
            className="btn sm danger mt-3"
            onClick={() => setConfirm(true)}
            disabled={loeschen.isPending}
          >
            {t("workplaces.delete")}
          </button>
          {loeschen.isError && (
            <p className="danger-text text-xs mt-2">{(loeschen.error as Error).message}</p>
          )}
          {confirm && (
            <ConfirmDialog
              title={t("workplaces.deleteTitle", { name: w.label || w.name })}
              confirmLabel={t("workplaces.delete")}
              pending={loeschen.isPending}
              onClose={() => setConfirm(false)}
              onConfirm={() => {
                setConfirm(false);
                loeschen.mutate();
              }}
            >
              {t("workplaces.deleteBody")}
            </ConfirmDialog>
          )}
        </>
      )}
    </div>
  );
}

/* embedded: see Runtimes — the tab carries the heading. */
export default function Workplaces({ me, embedded = false }: { me: Principal; embedded?: boolean }) {
  const { t } = useTranslation();
  const list = useQuery({
    queryKey: ["workplaces"],
    queryFn: () => api<Workplace[]>("/workplaces"),
  });

  return (
    <div>
      {!embedded && (
        <div className="flex items-baseline gap-3 mb-2">
          <h1 className="page-title">{t("workplaces.title")}</h1>
          <span className="muted">{t("workplaces.subtitle")}</span>
        </div>
      )}
      <p className="muted text-xs mb-4" style={{ maxWidth: 720 }}>
        {t("workplaces.desc")}
      </p>

      {list.isError && <p className="danger-text">{t("workplaces.loadError")}</p>}
      {(list.data ?? []).map((w) => (
        <Zeile key={w.name} w={w} me={me} />
      ))}

      {darfHolen(me.Role) && <Anlegen />}
      {darfHolen(me.Role) && <Dienstimages />}
    </div>
  );
}

/* Which images may run next to a sandbox.

   Stands on this page and not on the agent, because it is no property of an
   agent: a service image is the decision over which foreign code runs on the
   runner, and the organisation makes that once. On the agent there afterwards
   only stands WHICH of the permitted ones it takes — and from level 2 it takes
   it from the project's compose file without anyone typing it.

   Empty means: no service. That is the right setting for a fresh
   installation and the wrong one for an upgrade — which is why the migration
   took over what agents had already declared. */
function Dienstimages() {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [pattern, setPattern] = useState("");
  const [notiz, setNotiz] = useState("");
  const closed = useConfigClosed();

  const liste = useQuery({
    queryKey: ["service-images"],
    queryFn: listServiceImages,
  });
  const invalidate = () => qc.invalidateQueries({ queryKey: ["service-images"] });
  const hinzufuegen = useMutation({
    mutationFn: () => addServiceImage(pattern, notiz),
    onSuccess: () => {
      setPattern("");
      setNotiz("");
      invalidate();
    },
  });
  const entfernen = useMutation({
    mutationFn: (id: string) => deleteServiceImage(id),
    onSuccess: invalidate,
  });

  return (
    <div style={{ marginTop: 32, paddingTop: 16, borderTop: "0.5px solid var(--border)" }}>
      <h2 className="text-[17px] mb-1">{t("workplaces.serviceImages")}</h2>
      <p className="muted text-xs mb-3" style={{ maxWidth: 720 }}>
        {t("workplaces.serviceImagesDesc")}
      </p>
      {(liste.data ?? []).length === 0 && (
        <p className="muted text-xs mb-3">{t("workplaces.serviceImagesEmpty")}</p>
      )}
      {(liste.data ?? []).map((p) => (
        <div key={p.id} className="flex items-center gap-3 py-1">
          <code className="mono">{p.pattern}</code>
          {p.note && <span className="muted text-xs">{p.note}</span>}
          <button
            type="button"
            className="ghost text-xs"
            style={{ marginLeft: "auto" }}
            disabled={closed || entfernen.isPending}
            onClick={() => entfernen.mutate(p.id)}
          >
            {t("workplaces.serviceImagesRemove")}
          </button>
        </div>
      ))}
      <Refused of={entfernen} />
      {!closed && <div className="flex flex-wrap gap-2 items-center mt-3">
        <input
          className="mono"
          style={{ width: 220 }}
          placeholder="postgres:*"
          value={pattern}
          onChange={(e) => setPattern(e.target.value)}
          onKeyDown={(e) => e.key === "Enter" && pattern.trim() && hinzufuegen.mutate()}
        />
        <input
          style={{ flex: 1, minWidth: 160 }}
          placeholder={t("workplaces.serviceImagesNote")}
          value={notiz}
          onChange={(e) => setNotiz(e.target.value)}
        />
        <button
          type="button"
          className="btn"
          disabled={!pattern.trim() || hinzufuegen.isPending}
          onClick={() => hinzufuegen.mutate()}
        >
          {t("workplaces.serviceImagesAdd")}
        </button>
      </div>}
      {hinzufuegen.isError && (
        <p className="danger-text text-xs mt-2">
          {String((hinzufuegen.error as Error)?.message ?? "")}
        </p>
      )}
    </div>
  );
}

/* Registering an image of its own. It stands here and not as a free text field
   on the agent: there it was invisible (in no overview), undescribed (a
   registry address does not say what it is for) and a typo only came to light
   at the wake. Once created, it is then selected like every
   other. */
function Anlegen() {
  const { t } = useTranslation();
  const qc = useQueryClient();
  const [offen, setOffen] = useState(false);
  const [name, setName] = useState("");
  const [label, setLabel] = useState("");
  const [beschreibung, setBeschreibung] = useState("");
  const [image, setImage] = useState("");

  const anlegen = useMutation({
    mutationFn: () => createWorkplace({ name, label, description: beschreibung, image }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["workplaces"] });
      setOffen(false);
      setName("");
      setLabel("");
      setBeschreibung("");
      setImage("");
    },
  });

  if (!offen) {
    return (
      <button className="btn sm" onClick={() => setOffen(true)}>
        {t("workplaces.add")}
      </button>
    );
  }
  return (
    <form
      className="card"
      style={{ maxWidth: 640 }}
      onSubmit={(e) => {
        e.preventDefault();
        anlegen.mutate();
      }}
    >
      <h2 className="text-sm mb-2" style={{ fontWeight: 600 }}>
        {t("workplaces.add")}
      </h2>
      <label>{t("workplaces.fieldName")}</label>
      <input
        className="mono mb-2"
        value={name}
        onChange={(e) => setName(e.target.value)}
        placeholder="dev-flutter"
        required
      />
      <label>{t("workplaces.fieldLabel")}</label>
      <input className="mb-2" value={label} onChange={(e) => setLabel(e.target.value)} />
      <label>{t("workplaces.fieldDescription")}</label>
      <input
        className="mb-2"
        value={beschreibung}
        onChange={(e) => setBeschreibung(e.target.value)}
        placeholder={t("workplaces.fieldDescriptionHint")}
      />
      <label>{t("workplaces.fieldImage")}</label>
      <input
        className="mono mb-2"
        value={image}
        onChange={(e) => setImage(e.target.value)}
        placeholder="registry.example.com/team/sandbox:2026-08"
        required
      />
      {anlegen.isError && (
        <p className="danger-text text-xs mb-2">{(anlegen.error as Error).message}</p>
      )}
      <div className="flex gap-2">
        <button className="btn sm primary" type="submit" disabled={anlegen.isPending}>
          {t("workplaces.create")}
        </button>
        <button className="btn sm" type="button" onClick={() => setOffen(false)}>
          {t("modal.cancel")}
        </button>
      </div>
    </form>
  );
}

// Enthaelt shows the self-description of the image: expandable, because the list
// disturbs while you skim the workplaces and is needed exactly when someone
// selects one.
function Enthaelt({ provides }: { provides: WorkplaceProvides }) {
  const { t } = useTranslation();
  const sdks = Object.entries(provides.sdk_dirs ?? {});
  return (
    <details className="text-xs mb-2" style={{ maxWidth: 720 }}>
      <summary className="muted" style={{ cursor: "pointer" }}>
        {t("workplaces.contains", { count: provides.tools.length })}
      </summary>
      <ul className="mt-1" style={{ paddingLeft: 18, listStyle: "disc" }}>
        {provides.tools.map((tool) => (
          <li key={tool.name}>
            <span className="mono">
              {tool.name}
              {tool.version ? ` ${tool.version}` : ""}
            </span>
            {tool.note && <span className="muted"> — {tool.note}</span>}
          </li>
        ))}
      </ul>
      {sdks.length > 0 && (
        <>
          <div className="muted mt-2">{t("workplaces.sdkDirs")}</div>
          <ul style={{ paddingLeft: 18, listStyle: "disc" }}>
            {sdks.map(([name, wo]) => (
              <li key={name}>
                <span className="mono">{name}</span> <span className="muted">— {wo}</span>
              </li>
            ))}
          </ul>
        </>
      )}
      {provides.notes?.map((n, i) => (
        <p key={i} className="muted mt-2">
          {n}
        </p>
      ))}
    </details>
  );
}
