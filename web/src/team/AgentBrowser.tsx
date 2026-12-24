import { useCallback, useEffect, useRef, useState, type ClipboardEvent, type KeyboardEvent, type MouseEvent } from "react";
import { useTranslation } from "react-i18next";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { api, patch, put, type Agent, type ConfigVersion } from "../api";
import Gesicht, { type Zustand } from "../components/Gesicht";
import { NavIcon } from "../components/navicons";

/* The agent's open browser, live (#887): the page it has open, what it does on
 * it, and the way to pause it or to take over. The server decides who may do
 * what and ends a takeover by itself once nobody asks for the picture any
 * more, so everything here is only the view of it. */

type Step = { action: string; target?: string; state: "run" | "ok" | "failed"; at: string };
type Page = { url: string; title: string; width: number; height: number; back: boolean; forward: boolean; x?: number; y?: number };
export type LiveBrowser = {
  state: "open" | "none" | "busy" | "asleep" | "unsupported" | "withheld" | "unequipped";
  page?: Page;
  image?: string;
  rev?: string;
  steps: Step[];
  /** When the picture was taken, where it is the last one and not the page as it is now (#929). */
  at?: string;
  /** With unequipped: the organisation has the browser switched on. */
  enabled?: boolean;
  mode: "agent" | "paused" | "taken";
  by?: string;
  mine: boolean;
  may_act: boolean;
};
type Input = { type: string; [k: string]: unknown };

/* Keys that act rather than write; everything else of one character is text. */
const KEYS = ["Enter", "Tab", "Backspace", "Delete", "Escape", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End", "PageUp", "PageDown"];

export const withScheme = (u: string) => (/^https?:\/\//i.test(u) ? u : `https://${u}`);

export default function AgentBrowser({
  agent: a,
  zustand,
  darfGeben = false,
  darfFreischalten = false,
}: {
  agent: Agent;
  zustand: Zustand;
  /** May change what this agent has access to. */
  darfGeben?: boolean;
  /** May switch a system on for the organisation. */
  darfFreischalten?: boolean;
}) {
  const { t, i18n } = useTranslation();
  const qc = useQueryClient();
  const box = useRef<HTMLDivElement>(null);
  const shown = useRef<{ image?: string; rev?: string; page?: Page }>({});
  const [error, setError] = useState("");
  const [address, setAddress] = useState<string | null>(null);
  const [text, setText] = useState("");
  const base = `/agents/${a.id}/browser`;

  const { data, error: failed } = useQuery({
    queryKey: ["live-browser", a.id],
    queryFn: async () => {
      const want = Math.ceil(((box.current?.clientWidth || 640) * Math.min(window.devicePixelRatio || 1, 2)) / 100) * 100;
      const v = await api<LiveBrowser>(`${base}?width=${want}&have=${shown.current.rev ?? ""}`);
      if (v.page) shown.current = { image: v.image ?? shown.current.image, rev: v.rev, page: v.page };
      /* While the page is loading, and once the agent is done, the last picture stays. */
      else if (v.state === "withheld") shown.current = {};
      return { ...v, page: shown.current.page, image: shown.current.image };
    },
    retry: false,
    gcTime: 0,
    refetchInterval: (q) => (q.state.data?.state === "open" || q.state.data?.state === "busy" ? 1000 : 4000),
  });
  const refresh = useCallback(() => qc.invalidateQueries({ queryKey: ["live-browser", a.id] }), [qc, a.id]);

  const live = data?.state === "open" || data?.state === "busy";
  const mine = live && data?.mode === "taken" && data.mine;

  /* Whoever leaves the tab gives the browser back; the server's own end is for
     the window that was simply closed. */
  const held = useRef(false);
  held.current = !!mine;
  useEffect(
    () => () => {
      if (held.current) void api(`${base}/control`, { method: "POST", body: JSON.stringify({ mode: "agent" }) }).catch(() => {});
    },
    [base],
  );

  /* One after the other: a click has to arrive before what is typed into it. */
  const queue = useRef<Promise<unknown>>(Promise.resolve());
  const post = useCallback(
    (path: string, body: object) => {
      queue.current = queue.current
        .then(() => api(`${base}/${path}`, { method: "POST", body: JSON.stringify(body) }))
        .then(() => setError(""))
        .catch((e: Error) => setError(e.message))
        .then(refresh);
    },
    [base, refresh],
  );
  const control = (mode: LiveBrowser["mode"]) => post("control", { mode });
  const act = useCallback((e: Input) => post("input", e), [post]);

  /* The wheel moves the agent's page, gathered so that one turn of it is a
     few requests, not sixty. React's own wheel handler is passive. */
  const picture = useRef<HTMLDivElement>(null);
  const page = data?.page;
  const at = useCallback(
    (e: { clientX: number; clientY: number }) => {
      const r = picture.current!.getBoundingClientRect();
      return {
        x: Math.round(((e.clientX - r.left) / (r.width || 1)) * (page?.width ?? 0)),
        y: Math.round(((e.clientY - r.top) / (r.height || 1)) * (page?.height ?? 0)),
      };
    },
    [page?.width, page?.height],
  );
  useEffect(() => {
    const el = picture.current;
    if (!el || !mine) return;
    let sum = { dx: 0, dy: 0 };
    let timer: ReturnType<typeof setTimeout> | undefined;
    const wheel = (e: WheelEvent) => {
      e.preventDefault();
      sum = { dx: sum.dx + e.deltaX, dy: sum.dy + e.deltaY };
      const p = at(e);
      timer ??= setTimeout(() => {
        act({ type: "scroll", ...p, dx: Math.round(sum.dx), dy: Math.round(sum.dy) });
        sum = { dx: 0, dy: 0 };
        timer = undefined;
      }, 120);
    };
    el.addEventListener("wheel", wheel, { passive: false });
    return () => {
      el.removeEventListener("wheel", wheel);
      clearTimeout(timer);
    };
  }, [mine, at, act]);

  const typed = (e: KeyboardEvent) => {
    if (!mine || e.nativeEvent.isComposing) return;
    const cmd = e.metaKey || e.ctrlKey;
    if (KEYS.includes(e.key)) {
      e.preventDefault();
      act({ type: "key", key: e.shiftKey ? `Shift+${e.key}` : e.key });
    } else if (e.key.length === 1 && !cmd) {
      e.preventDefault();
      act({ type: "text", text: e.key });
    }
  };
  const pasted = (e: ClipboardEvent) => {
    const s = e.clipboardData.getData("text");
    if (mine && s) act({ type: "text", text: s });
  };

  /* The one step to a browser: switched on for the organisation where it is
     not yet, and the agent's line in ACCESS.md. */
  const give = useMutation({
    mutationFn: async () => {
      if (!data?.enabled) await patch("/targets/browser", { enabled: true });
      const cfg = await api<ConfigVersion>(`/agents/${a.id}/config`);
      const text = cfg.files["ACCESS.md"] ?? "";
      const before = text.split("\n").filter((l) => !/^\s*-?\s*system:\s*browser\s+scopes?:\s*none\b/.test(l)).join("\n").trimEnd();
      await put(`/agents/${a.id}/config`, {
        files: { ...cfg.files, "ACCESS.md": /^\s*-?\s*system:\s*browser(?=[\s,]|$)/m.test(before) ? before : `${before ? `${before}\n` : ""}- system: browser\n` },
      });
    },
    onSuccess: () => {
      void qc.invalidateQueries({ queryKey: ["config", a.id] });
      void qc.invalidateQueries({ queryKey: ["agent-systems", a.id] });
      void refresh();
    },
  });

  const name = a.display_name;
  const last = data?.steps[data.steps.length - 1];
  const doing = last ? t(`liveBrowser.step.${last.action}`, { defaultValue: last.action }) : t("liveBrowser.idle");
  const [who, what] = !data
    ? ["", ""]
    : !live
      ? [t("liveBrowser.last"), data.at ? new Date(data.at).toLocaleString(i18n.language, { dateStyle: "medium", timeStyle: "short" }) : ""]
    : data.mode === "agent"
      ? [t("liveBrowser.agentHas", { name }), doing]
      : data.mode === "paused"
        ? [t("liveBrowser.agentPaused", { name }), t("liveBrowser.pausedBy", { by: data.by })]
        : [data.mine ? t("liveBrowser.youHave") : t("liveBrowser.otherHas", { by: data.by }), t("liveBrowser.waits", { name })];

  if (!data || !page || !data.image) {
    const state = data?.state ?? "loading";
    return (
      <div className="lb" ref={box}>
        <div className="lb-leer" role="status">
          <Gesicht schluessel={a.slug} zustand={zustand} groesse={64} />
          {state === "unequipped" && !failed ? (
            <>
              <h3>{t("liveBrowser.unequipped", { name })}</h3>
              {darfGeben && (data?.enabled || darfFreischalten) ? (
                <>
                  <p>{t("liveBrowser.giveHint", { name })}</p>
                  <button className="btn primary" disabled={give.isPending} onClick={() => give.mutate()}>
                    {t("liveBrowser.give")}
                  </button>
                  {give.error && <p className="error">{give.error.message}</p>}
                </>
              ) : (
                <p>{t("liveBrowser.giveAsk", { name })}</p>
              )}
            </>
          ) : (
          <p>{failed ? failed.message : t(`liveBrowser.${state === "open" || state === "busy" ? "loading" : state}`, { name })}</p>
          )}
        </div>
      </div>
    );
  }

  return (
    <div className="lb" ref={box}>
      <div className="lb-tabs">
        <span className="lb-tab" title={page.title}>
          {page.title || page.url}
        </span>
      </div>
      <form
        className="lb-bar"
        onSubmit={(e) => {
          e.preventDefault();
          if (address?.trim()) act({ type: "navigate", url: withScheme(address.trim()) });
          setAddress(null);
        }}
      >
        <button type="button" className="lb-nav zurueck" disabled={!mine || !page.back} aria-label={t("liveBrowser.back")} onClick={() => act({ type: "back" })}>
          <NavIcon name="chevron" />
        </button>
        <button type="button" className="lb-nav" disabled={!mine || !page.forward} aria-label={t("liveBrowser.forward")} onClick={() => act({ type: "forward" })}>
          <NavIcon name="chevron" />
        </button>
        <button type="button" className="lb-nav" disabled={!mine} aria-label={t("liveBrowser.reload")} onClick={() => act({ type: "reload" })}>
          <NavIcon name="reload" />
        </button>
        <label className="lb-adresse">
          {page.url.startsWith("https:") && <NavIcon name="lock" />}
          <input
            aria-label={t("liveBrowser.address")}
            value={address ?? page.url}
            readOnly={!mine}
            spellCheck={false}
            autoCapitalize="none"
            onChange={(e) => setAddress(e.target.value)}
            onBlur={() => setAddress(null)}
          />
        </label>
      </form>
      <div className="lb-seite">
        <div
          ref={picture}
          className={`lb-bild${mine ? " hand" : ""}`}
          tabIndex={mine ? 0 : undefined}
          onClick={(e: MouseEvent) => {
            if (!mine) return;
            picture.current?.focus();
            act({ type: "click", ...at(e) });
          }}
          onKeyDown={typed}
          onPaste={pasted}
        >
          <img src={`data:image/jpeg;base64,${data.image}`} alt={t("liveBrowser.picture", { name })} draggable={false} />
          {live && data.mode !== "taken" && page.x !== undefined && page.y !== undefined && (
            <div className="lb-zeiger" aria-hidden="true" style={{ left: `${(page.x / page.width) * 100}%`, top: `${(page.y / page.height) * 100}%` }}>
              <svg viewBox="0 0 16 16">
                <path d="M2 1l11 7-5 1.2L5.5 14z" />
              </svg>
              <span>{name}</span>
            </div>
          )}
        </div>
      </div>
      {mine && (
        <form
          className="lb-tippen"
          onSubmit={(e) => {
            e.preventDefault();
            if (text) act({ type: "text", text });
            setText("");
          }}
        >
          <input value={text} onChange={(e) => setText(e.target.value)} placeholder={t("liveBrowser.typeHere")} aria-label={t("liveBrowser.typeHere")} autoComplete="off" />
          <button className="btn sm" disabled={!text}>
            {t("liveBrowser.insert")}
          </button>
          {(
            [
              ["⌫", "Backspace", "delete"],
              ["⇥", "Tab", "tabKey"],
              ["⏎", "Enter", "enter"],
            ] as const
          ).map(([sign, key, label]) => (
            <button key={key} type="button" className="lb-nav" aria-label={t(`liveBrowser.${label}`)} title={t(`liveBrowser.${label}`)} onClick={() => act({ type: "key", key })}>
              {sign}
            </button>
          ))}
        </form>
      )}
      <div className="lb-stand">
        <Gesicht schluessel={a.slug} zustand={data.mode === "agent" ? zustand : "waiting"} groesse={34} />
        <div role="status">
          <b>{who}</b>
          <small>{what}</small>
          {(error || failed) && <small className="error">{error || failed?.message}</small>}
        </div>
        {live && data.may_act && data.mode !== "taken" && (
          <>
            <button
              className="lb-nav"
              aria-label={t(data.mode === "paused" ? "liveBrowser.resume" : "liveBrowser.pause")}
              title={t(data.mode === "paused" ? "liveBrowser.resume" : "liveBrowser.pause")}
              onClick={() => control(data.mode === "paused" ? "agent" : "paused")}
            >
              <NavIcon name={data.mode === "paused" ? "play" : "pause"} />
            </button>
            <button className="btn" onClick={() => control("taken")}>
              {t("liveBrowser.takeOver")}
            </button>
          </>
        )}
        {mine && (
          <button className="btn primary" onClick={() => control("agent")}>
            {t("liveBrowser.giveBack")}
          </button>
        )}
      </div>
      {data.steps.length > 0 && (
        <div className="lb-schritte">
          {t("liveBrowser.steps")}
          <ol>
            {data.steps.map((s, i) => {
              const label = t(`liveBrowser.step.${s.action}`, { defaultValue: s.action });
              return <li key={`${s.at}${i}`} className={s.state} aria-label={label} title={s.target ? `${label} · ${s.target}` : label} />;
            })}
          </ol>
        </div>
      )}
    </div>
  );
}
