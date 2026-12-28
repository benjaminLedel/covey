import { useCallback, useEffect, useRef, useState, type ClipboardEvent, type KeyboardEvent, type PointerEvent } from "react";
import { useTranslation } from "react-i18next";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { api, patch, put, type Agent, type ConfigVersion } from "../api";
import Gesicht, { type Zustand } from "../components/Gesicht";
import { NavIcon } from "../components/navicons";
import { useZeigerweg, type Move } from "./zeigerweg";

/* The agent's open browser, live (#887): the page it has open, what it does on
 * it, and the way to pause it or to take over. The server decides who may do
 * what and ends a takeover by itself once nobody asks for the picture any
 * more, so everything here is only the view of it. */

type Step = { action: string; target?: string; state: "run" | "ok" | "failed"; at: string };
type Page = { url: string; title: string; width: number; height: number; back: boolean; forward: boolean; x?: number; y?: number; trail?: Move[] };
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
  /** Asked for while the agent slept; its sandbox is starting. */
  opening?: boolean;
  /** The caller may let the agent stay signed in on the open page (#980). */
  may_keep?: boolean;
  /** What the agent waits for a person at its browser for (#959). */
  asks?: string;
};
type Input = { type: string; [k: string]: unknown };

/* Where a browser opened by hand begins when it has been nowhere yet. */
const START = "https://www.bing.com/";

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
  const seite = useRef<HTMLDivElement>(null);
  const shown = useRef<{ image?: string; rev?: string; page?: Page }>({});
  const [error, setError] = useState("");
  const [address, setAddress] = useState<string | null>(null);
  const [text, setText] = useState("");
  const base = `/agents/${a.id}/browser`;
  /* Opened from here: taken over as soon as the sandbox is up. */
  const [oeffnet, setOeffnet] = useState(false);

  const { data, error: failed } = useQuery({
    queryKey: ["live-browser", a.id],
    queryFn: async () => {
      const want = Math.ceil(((box.current?.clientWidth || 640) * Math.min(window.devicePixelRatio || 1, 2)) / 100) * 100;
      /* The page takes the size of the place it is shown in (#954). Before the
         first picture that is the whole view, less the bars around the page. */
      const r = seite.current?.getBoundingClientRect() ?? box.current?.getBoundingClientRect();
      const size = r && r.width > 0 ? `&w=${Math.round(r.width)}&h=${Math.round(seite.current ? r.height : Math.max(r.height - 150, 300))}` : "";
      const v = await api<LiveBrowser>(`${base}?width=${want}&have=${shown.current.rev ?? ""}${size}`);
      if (v.page) shown.current = { image: v.image ?? shown.current.image, rev: v.rev, page: v.page };
      /* While the page is loading, and once the agent is done, the last picture stays. */
      else if (v.state === "withheld") shown.current = {};
      return { ...v, page: shown.current.page, image: shown.current.image };
    },
    retry: false,
    gcTime: 0,
    refetchInterval: (q) => (q.state.data?.state === "open" || q.state.data?.state === "busy" ? 500 : q.state.data?.opening || oeffnet ? 1000 : 4000),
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
        .then(() => api<{ not_kept?: string } | undefined>(`${base}/${path}`, { method: "POST", body: JSON.stringify(body) }))
        .then((r) => setError(r?.not_kept ? t("liveBrowser.notKept", { reason: r.not_kept }) : ""))
        .catch((e: Error) => setError(e.message))
        .then(refresh);
    },
    [base, refresh, t],
  );
  const control = (mode: LiveBrowser["mode"]) => {
    setBleibt(null);
    post("control", { mode });
  };
  /* Whoever signed in decides whether the agent stays signed in (#980). It is
     suggested where the agent had asked for the step. */
  const [bleibt, setBleibt] = useState<boolean | null>(null);
  const seitenHost = data?.page?.url.startsWith("https://") ? new URL(data.page.url).hostname.replace(/^www\./, "") : "";
  const fragtBleiben = !!(mine && data?.may_keep && seitenHost);
  const bleiben = fragtBleiben && (bleibt ?? !!data?.asks);
  const zurueck = (done: boolean) => {
    setBleibt(null);
    post("control", { mode: "agent", ...(done && { done }), ...(bleiben && { keep: true }) });
  };
  /* The step the agent asked for is done: given back, and its task goes on. */
  const fertig = () => zurueck(true);
  const act = useCallback((e: Input) => post("input", e), [post]);

  const oeffnen = useMutation({
    mutationFn: () => api(`${base}/open`, { method: "POST" }),
    onMutate: () => {
      setError("");
      setOeffnet(true);
    },
    onSuccess: refresh,
    onError: (e: Error) => {
      setOeffnet(false);
      setError(e.message);
    },
  });
  const war = useRef(false);
  useEffect(() => {
    if (!oeffnet || !data || oeffnen.isPending) return;
    if (data.opening) war.current = true;
    if (data.state === "none" || data.state === "open") {
      setOeffnet(false);
      war.current = false;
      control("taken");
      if (data.state === "none") act({ type: "navigate", url: data.page?.url || START });
    } else if (war.current && !data.opening) {
      setOeffnet(false);
      war.current = false;
      setError(t("liveBrowser.openFailed"));
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [data, oeffnet, oeffnen.isPending]);
  const oeffnenKnopf = data?.may_act && (data.state === "asleep" || data.state === "none") && (
    <button className="btn" disabled={oeffnet} onClick={() => oeffnen.mutate()}>
      {t(oeffnet ? "liveBrowser.opening" : "liveBrowser.open")}
    </button>
  );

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

  const weg = useZeigerweg(page?.trail, page?.x !== undefined && page.y !== undefined ? { x: page.x, y: page.y } : undefined);

  /* Hovering. Only while nothing else is on its way: the place of the mouse a
     moment ago is of no use to anybody. */
  const gerade = useRef(false);
  const druck = useRef<{ x: number; y: number; cx: number; cy: number } | null>(null);
  const ueber = (e: PointerEvent) => {
    if (!mine || e.pointerType === "touch" || gerade.current || druck.current) return;
    gerade.current = true;
    const p = at(e);
    queue.current = queue.current
      .then(() => api(`${base}/input`, { method: "POST", body: JSON.stringify({ type: "move", ...p }) }))
      .catch(() => {})
      .then(() => new Promise((r) => setTimeout(r, 80)))
      .then(() => {
        gerade.current = false;
      });
  };
  const letzter = useRef({ t: 0, x: 0, y: 0, n: 0 });
  const los = (e: PointerEvent) => {
    const d = druck.current;
    druck.current = null;
    if (!mine || !d) return;
    const p = at(e);
    if (Math.hypot(e.clientX - d.cx, e.clientY - d.cy) > 6) {
      act({ type: "drag", x: d.x, y: d.y, tx: p.x, ty: p.y });
      return;
    }
    const l = letzter.current;
    const n = Date.now() - l.t < 400 && Math.hypot(e.clientX - l.x, e.clientY - l.y) < 6 ? Math.min(l.n + 1, 3) : 1;
    letzter.current = { t: Date.now(), x: e.clientX, y: e.clientY, n };
    act({ type: "click", ...p, count: n });
  };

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

  const bitte = data?.asks && (
    <div className="lb-bitte" role="note">
      <b>{t("liveBrowser.asks", { name })}</b>
      <p>{data.asks}</p>
    </div>
  );

  if (!data || !page || !data.image) {
    const state = data?.state ?? "loading";
    return (
      <div className="lb" ref={box}>
        {bitte}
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
          <>
            <p>{failed ? failed.message : t(`liveBrowser.${state === "open" || state === "busy" ? "loading" : state}`, { name })}</p>
            {oeffnenKnopf}
            {error && <p className="error">{error}</p>}
          </>
          )}
        </div>
      </div>
    );
  }

  return (
    <div className="lb" ref={box}>
      {bitte}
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
      <div className="lb-seite" ref={seite}>
        <div
          ref={picture}
          className={`lb-bild${mine ? " hand" : live && data.may_act && data.mode !== "taken" ? " frei" : ""}`}
          tabIndex={mine ? 0 : undefined}
          onClick={() => {
            /* The first click takes the browser over and does nothing on the
               page: nobody should press a button there by reaching for it. */
            if (live && data.may_act && data.mode !== "taken") control("taken");
          }}
          onPointerDown={(e) => {
            if (!mine || e.button !== 0) return;
            picture.current?.focus();
            druck.current = { ...at(e), cx: e.clientX, cy: e.clientY };
            try {
              e.currentTarget.setPointerCapture(e.pointerId);
            } catch {
              // The pointer is already up again; the release arrives anyway.
            }
          }}
          onPointerMove={ueber}
          onPointerUp={los}
          onPointerCancel={() => (druck.current = null)}
          onKeyDown={typed}
          onPaste={pasted}
        >
          <img src={`data:image/jpeg;base64,${data.image}`} alt={t("liveBrowser.picture", { name })} draggable={false} />
          {live &&
            weg.clicks.map((c) => (
              <i key={c.n} className="lb-klick" aria-hidden="true" style={{ left: `${(c.x / page.width) * 100}%`, top: `${(c.y / page.height) * 100}%` }} />
            ))}
          {/* One's own hand is the cursor itself. */}
          {live && !mine && weg.place && (
            <div className="lb-zeiger" aria-hidden="true" style={{ left: `${(weg.place.x / page.width) * 100}%`, top: `${(weg.place.y / page.height) * 100}%` }}>
              <svg viewBox="0 0 16 16">
                <path d="M2 1l11 7-5 1.2L5.5 14z" />
              </svg>
              <span>{data.mode === "taken" ? data.by : name}</span>
            </div>
          )}
          {live && data.may_act && data.mode !== "taken" && <span className="lb-hinweis">{t("liveBrowser.clickToControl")}</span>}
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
      {fragtBleiben && (
        <label className="lb-bleiben">
          <input type="checkbox" checked={bleiben} onChange={(e) => setBleibt(e.target.checked)} />
          <span>{t("liveBrowser.stay", { name, site: seitenHost })}</span>
        </label>
      )}
      <div className="lb-stand">
        <Gesicht schluessel={a.slug} zustand={data.mode === "agent" ? zustand : "waiting"} groesse={34} />
        <div role="status">
          <b>{who}</b>
          <small>{what}</small>
          {(error || failed) && <small className="error">{error || failed?.message}</small>}
        </div>
        {oeffnenKnopf}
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
            <button className={`btn${data.asks ? " primary" : ""}`} onClick={() => control("taken")}>
              {t("liveBrowser.takeOver")}
            </button>
          </>
        )}
        {mine && (
          <button className={`btn${data.asks ? "" : " primary"}`} onClick={() => zurueck(false)}>
            {t("liveBrowser.giveBack")}
          </button>
        )}
        {mine && data.asks && (
          <button className="btn primary" onClick={fertig}>
            {t("liveBrowser.done")}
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
