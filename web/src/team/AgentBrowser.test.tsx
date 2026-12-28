import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, fireEvent, screen, waitFor } from "@testing-library/react";
import AgentBrowser, { withScheme, type LiveBrowser } from "./AgentBrowser";
import type { Agent } from "../api";
import { renderWithProviders, useGerman } from "../test/render";

const agent = { id: "a1", slug: "mira", display_name: "Mira" } as Agent;

/* A server that keeps who has the browser, as the control plane does. */
function server(v: Partial<LiveBrowser> = {}) {
  const sent: { path: string; body: Record<string, unknown> }[] = [];
  const notKept: { why?: string } = {};
  const now: LiveBrowser = {
    state: "open",
    page: { url: "https://shop.example.org/prices", title: "Prices", width: 1000, height: 500, back: true, forward: false, x: 100, y: 50 },
    image: "AAAA",
    rev: "r1",
    steps: [{ action: "type", target: "#q", state: "ok", at: "2026-09-26T10:00:00Z" }],
    mode: "agent",
    mine: false,
    may_act: true,
    ...v,
  };
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      if (init?.method === "POST") {
        const body = init.body ? JSON.parse(init.body as string) : {};
        sent.push({ path: url.split("/browser/")[1], body });
        if (url.endsWith("/control")) Object.assign(now, { mode: body.mode, mine: body.mode !== "agent", by: "Test" });
        return new Response(JSON.stringify(body.keep ? { not_kept: notKept.why } : {}), { status: 200 });
      }
      const same = url.includes(`have=${now.rev}`);
      return new Response(JSON.stringify({ ...now, image: same ? undefined : now.image }), { status: 200 });
    }),
  );
  return { sent, now, notKept };
}

beforeEach(() => useGerman());
afterEach(() => vi.unstubAllGlobals());

describe("AgentBrowser", () => {
  it("keeps the last page once the agent is asleep, without a hand on it", async () => {
    server({ state: "asleep", at: "2026-09-26T10:00:00Z" });
    renderWithProviders(<AgentBrowser agent={agent} zustand="sleeping" />);
    await screen.findByAltText("Die Seite, die Mira offen hat");
    expect(screen.getByText("Zuletzt offen")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Übernehmen" })).not.toBeInTheDocument();
  });

  it("says that the agent has no browser, and gives one in a single step", async () => {
    const calls: { method: string; url: string; body: unknown }[] = [];
    let given = false;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string, init?: RequestInit) => {
        const method = init?.method ?? "GET";
        if (method !== "GET") calls.push({ method, url, body: JSON.parse(init!.body as string) });
        if (method === "PUT") given = true;
        if (url.endsWith("/config")) return new Response(JSON.stringify({ files: { "SOUL.md": "# Mira", "ACCESS.md": "- system: jira scope: read\n" } }), { status: 200 });
        return new Response(JSON.stringify({ state: given ? "asleep" : "unequipped", steps: [], mode: "agent", mine: false, may_act: false }), { status: 200 });
      }),
    );
    renderWithProviders(<AgentBrowser agent={agent} zustand="sleeping" darfGeben darfFreischalten />);
    fireEvent.click(await screen.findByRole("button", { name: "Browser geben" }));
    await screen.findByText(/Mira schläft/);
    expect(calls).toEqual([
      { method: "PATCH", url: "/api/v1/targets/browser", body: { enabled: true } },
      { method: "PUT", url: "/api/v1/agents/a1/config", body: { files: { "SOUL.md": "# Mira", "ACCESS.md": "- system: jira scope: read\n- system: browser\n" } } },
    ]);
  });

  it("offers no browser to whoever may not give one", async () => {
    server({ state: "unequipped", page: undefined, image: undefined, enabled: false });
    renderWithProviders(<AgentBrowser agent={agent} zustand="sleeping" darfGeben />);
    await screen.findByText("Mira hat noch keinen Browser.");
    expect(screen.queryByRole("button")).not.toBeInTheDocument();
  });

  it("shows the page and what the agent does, without letting anyone act", async () => {
    const { sent } = server({ may_act: false });
    renderWithProviders(<AgentBrowser agent={agent} zustand="working" />);
    const img = await screen.findByAltText("Die Seite, die Mira offen hat");
    expect(screen.getByText("Mira steuert")).toBeInTheDocument();
    expect(screen.getByText("füllt ein Feld aus")).toBeInTheDocument();
    expect(screen.getByLabelText("Adresse")).toHaveAttribute("readonly");
    expect(screen.queryByRole("button", { name: "Übernehmen" })).not.toBeInTheDocument();
    fireEvent.click(img);
    expect(sent).toEqual([]);
  });

  it("sends clicks and keys in order once taken over, and gives back on leaving", async () => {
    const { sent } = server();
    const { unmount } = renderWithProviders(<AgentBrowser agent={agent} zustand="working" />);
    fireEvent.click(await screen.findByRole("button", { name: "Übernehmen" }));
    await screen.findByText("Du steuerst");
    const picture = screen.getByAltText("Die Seite, die Mira offen hat").parentElement!;
    picture.getBoundingClientRect = () => ({ left: 0, top: 0, width: 500, height: 250 }) as DOMRect;
    fireEvent.pointerDown(picture, { clientX: 50, clientY: 25 });
    fireEvent.pointerUp(picture, { clientX: 50, clientY: 25 });
    fireEvent.keyDown(picture, { key: "x" });
    fireEvent.keyDown(picture, { key: "Enter" });
    await waitFor(() => expect(sent).toHaveLength(4));
    expect(sent.slice(1).map((s) => s.body)).toEqual([
      { type: "click", x: 100, y: 50, count: 1 },
      { type: "text", text: "x" },
      { type: "key", key: "Enter" },
    ]);
    unmount();
    await waitFor(() => expect(sent[4]?.body).toEqual({ mode: "agent" }));
  });

  it("lets whoever signed in decide whether the agent stays signed in (#980)", async () => {
    const { sent, now, notKept } = server({ may_keep: true });
    renderWithProviders(<AgentBrowser agent={agent} zustand="working" />);
    const round = async (button: string, tick = false) => {
      fireEvent.click(await screen.findByRole("button", { name: "Übernehmen" }));
      const box = await screen.findByRole("checkbox", { name: "Mira auf shop.example.org angemeldet lassen" });
      if (tick) fireEvent.click(box);
      fireEvent.click(screen.getByRole("button", { name: button }));
      await waitFor(() => expect(screen.queryByRole("checkbox")).not.toBeInTheDocument());
    };
    await round("Zurückgeben");
    notKept.why = "nothing to keep";
    await round("Zurückgeben", true);
    await screen.findByText(/nothing to keep/);
    notKept.why = undefined;
    now.asks = "Bitte melde dich an.";
    await screen.findByText(now.asks);
    await round("Erledigt, weiter");
    await round("Erledigt, weiter", true);
    expect(sent.map((s) => s.body).filter((b) => b.mode === "agent")).toEqual([
      { mode: "agent" },
      { mode: "agent", keep: true },
      { mode: "agent", done: true, keep: true },
      { mode: "agent", done: true },
    ]);
  });

  it("takes over with a click on the picture, tells a double click and drags (#954)", async () => {
    const { sent } = server();
    renderWithProviders(<AgentBrowser agent={agent} zustand="working" />);
    const picture = (await screen.findByAltText("Die Seite, die Mira offen hat")).parentElement!;
    picture.getBoundingClientRect = () => ({ left: 0, top: 0, width: 500, height: 250 }) as DOMRect;
    fireEvent.click(picture, { clientX: 50, clientY: 25 });
    await screen.findByText("Du steuerst");
    expect(sent.map((s) => s.body)).toEqual([{ mode: "taken" }]);
    const down = (x: number, to = x) => {
      fireEvent.pointerDown(picture, { clientX: x, clientY: 25 });
      fireEvent.pointerUp(picture, { clientX: to, clientY: 25 });
    };
    down(50);
    down(50);
    down(100, 200);
    await waitFor(() => expect(sent).toHaveLength(4));
    expect(sent.slice(1).map((s) => s.body)).toEqual([
      { type: "click", x: 100, y: 50, count: 1 },
      { type: "click", x: 100, y: 50, count: 2 },
      { type: "drag", x: 200, y: 50, tx: 400, ty: 50 },
    ]);
  });

  it("shows the way of the pointer, one place after the other (#954)", async () => {
    const { now } = server();
    now.page!.trail = [{ n: 1, x: 100, y: 50 }];
    const { container } = renderWithProviders(<AgentBrowser agent={agent} zustand="working" />);
    await screen.findByAltText("Die Seite, die Mira offen hat");
    const left = () => container.querySelector<HTMLElement>(".lb-zeiger")!.style.left;
    expect(left()).toBe("10%");
    now.page = { ...now.page!, x: 300, trail: [...now.page!.trail!, { n: 2, x: 200, y: 50 }, { n: 3, x: 300, y: 50, click: true }] };
    const seen = new Set<string>();
    await waitFor(() => {
      seen.add(left());
      expect(container.querySelector(".lb-klick")).toBeInTheDocument();
    }, { interval: 20, timeout: 3000 });
    expect([...seen]).toEqual(["10%", "20%", "30%"].slice(0, seen.size));
    expect(seen.has("20%")).toBe(true);
    await act(async () => {});
  });

  it("opens the browser of a sleeping agent and takes it over (#954)", async () => {
    const { sent, now } = server({ state: "asleep", at: "2026-09-26T10:00:00Z" });
    renderWithProviders(<AgentBrowser agent={agent} zustand="sleeping" />);
    fireEvent.click(await screen.findByRole("button", { name: "Browser öffnen" }));
    await waitFor(() => expect(sent.map((s) => s.path)).toEqual(["open"]));
    expect(screen.getByRole("button", { name: "Wird geöffnet …" })).toBeDisabled();
    now.state = "none";
    await waitFor(() => expect(sent).toHaveLength(3), { timeout: 3000 });
    expect(sent.slice(1).map((s) => s.body)).toEqual([{ mode: "taken" }, { type: "navigate", url: "https://shop.example.org/prices" }]);
  });

  it("says what the agent asks for, and wakes it once that is done (#959)", async () => {
    const { sent, now } = server({ asks: "Bitte bestätige, dass du kein Roboter bist." });
    renderWithProviders(<AgentBrowser agent={agent} zustand="waiting" />);
    await screen.findByText("Bitte bestätige, dass du kein Roboter bist.");
    expect(screen.queryByRole("button", { name: "Erledigt, weiter" })).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Übernehmen" }));
    fireEvent.click(await screen.findByRole("button", { name: "Erledigt, weiter" }));
    await waitFor(() => expect(sent.map((s) => s.body)).toEqual([{ mode: "taken" }, { mode: "agent", done: true }]));
    delete now.asks;
  });

  it("says why there is nothing to see", async () => {
    server({ state: "unsupported", page: undefined, image: undefined });
    renderWithProviders(<AgentBrowser agent={agent} zustand="sleeping" />);
    expect(await screen.findByText(/lässt sich noch nicht beobachten/)).toBeInTheDocument();
  });

  it("completes an address", () => {
    expect(withScheme("example.org")).toBe("https://example.org");
    expect(withScheme("http://example.org")).toBe("http://example.org");
  });
});
