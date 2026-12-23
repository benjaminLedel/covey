import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import AgentBrowser, { withScheme, type LiveBrowser } from "./AgentBrowser";
import type { Agent } from "../api";
import { renderWithProviders, useGerman } from "../test/render";

const agent = { id: "a1", slug: "mira", display_name: "Mira" } as Agent;

/* A server that keeps who has the browser, as the control plane does. */
function server(v: Partial<LiveBrowser> = {}) {
  const sent: { path: string; body: Record<string, unknown> }[] = [];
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
        const body = JSON.parse(init.body as string);
        sent.push({ path: url.split("/browser/")[1], body });
        if (url.endsWith("/control")) Object.assign(now, { mode: body.mode, mine: body.mode !== "agent", by: "Test" });
        return new Response(JSON.stringify({}), { status: 200 });
      }
      const same = url.includes(`have=${now.rev}`);
      return new Response(JSON.stringify({ ...now, image: same ? undefined : now.image }), { status: 200 });
    }),
  );
  return { sent, now };
}

beforeEach(() => useGerman());
afterEach(() => vi.unstubAllGlobals());

describe("AgentBrowser", () => {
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
    fireEvent.click(picture, { clientX: 50, clientY: 25 });
    fireEvent.keyDown(picture, { key: "x" });
    fireEvent.keyDown(picture, { key: "Enter" });
    await waitFor(() => expect(sent).toHaveLength(4));
    expect(sent.slice(1).map((s) => s.body)).toEqual([
      { type: "click", x: 100, y: 50 },
      { type: "text", text: "x" },
      { type: "key", key: "Enter" },
    ]);
    unmount();
    await waitFor(() => expect(sent[4]?.body).toEqual({ mode: "agent" }));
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
