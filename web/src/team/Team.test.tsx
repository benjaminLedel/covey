import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { screen, waitFor } from "@testing-library/react";
import { useLocation } from "react-router";
import Team from "./Team";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";

/* Conversations never opens an empty page (#893): beside its list it goes on
   to the conversation on top; on a phone the list is the page. */

const agent = (id: string, name: string) => ({
  id,
  slug: name.toLowerCase(),
  display_name: name,
  hired_at: "2026-01-01T00:00:00Z",
  status: "sleeping",
  killed: false,
});

const antworten = (agents: unknown[]) => ({
  "/api/v1/agents": agents,
  "/api/v1/departments": [],
  "/api/v1/inbox": { items: [], total: 0, pending: 0 },
  "/api/v1/me/threads": {
    threads: [
      { agent_id: "a-1", unread: 0, last_at: "2026-01-02T00:00:00Z", last_text: "älter" },
      { agent_id: "a-2", unread: 0, last_at: "2026-01-03T00:00:00Z", last_text: "neuer" },
    ],
  },
  "/api/v1/conversations": { conversations: [] },
});

function Ort() {
  return <output data-testid="ort">{useLocation().pathname}</output>;
}

const schmal = (ja: boolean) =>
  vi.stubGlobal("matchMedia", (q: string) => ({
    matches: ja,
    media: q,
    addEventListener: () => {},
    removeEventListener: () => {},
  }));

const zeige = () =>
  renderWithProviders(
    <>
      <Team me={{ ...testPrincipal(), TeamSurface: true }} onLogout={() => {}} />
      <Ort />
    </>,
    { route: "/team" },
  );

describe("Gespräche", () => {
  beforeEach(() => useGerman());
  afterEach(() => vi.unstubAllGlobals());

  it("öffnet neben der Liste das oberste Gespräch", async () => {
    schmal(false);
    mockFetch(antworten([agent("a-1", "Bea"), agent("a-2", "Cem")]));
    zeige();
    await waitFor(() => expect(screen.getByTestId("ort")).toHaveTextContent("/team/a-2"));
  });

  it("bleibt auf dem Telefon die Liste", async () => {
    schmal(true);
    mockFetch(antworten([agent("a-1", "Bea"), agent("a-2", "Cem")]));
    zeige();
    await screen.findByText("Bea");
    await new Promise((r) => setTimeout(r, 200));
    expect(screen.getByTestId("ort").textContent).toBe("/team");
  });

  it("sagt ohne Kollegen, was zu tun ist", async () => {
    schmal(false);
    mockFetch(antworten([]));
    zeige();
    expect(await screen.findByText(/Wählen Sie links einen Kollegen/)).toBeInTheDocument();
  });
});
