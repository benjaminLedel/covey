import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import { AnmeldungenListe } from "./Anmeldungen";
import { renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());
afterEach(() => vi.unstubAllGlobals());

it("lists where the agent is signed in, and signs it out (#980)", async () => {
  let sessions = [
    { site: "example.com", since: "2026-12-20T10:00:00Z", by: "Ada" },
    { site: "example.org", since: "2026-12-21T10:00:00Z" },
  ];
  const gone: string[] = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      if (init?.method === "DELETE") {
        gone.push(url);
        sessions = sessions.slice(1);
        return new Response(null, { status: 204 });
      }
      return new Response(JSON.stringify(url.endsWith("/sessions") ? sessions : []), { status: 200 });
    }),
  );
  renderWithProviders(
    <AnmeldungenListe agentId="a1" name="Mira" neu={false} onNeu={() => {}} entfernen={(key, los) => <button onClick={los}>{key}</button>} />,
  );
  expect(await screen.findByText("Angemeldet bei")).toBeInTheDocument();
  expect(screen.getByText("seit 20.12.2026 · durch Ada")).toBeInTheDocument();
  expect(screen.getByText("seit 21.12.2026")).toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "session:example.com" }));
  await waitFor(() => expect(screen.queryByText("example.com")).not.toBeInTheDocument());
  expect(gone).toEqual(["/api/v1/agents/a1/sessions?site=example.com"]);
});

it("says which accounts the agent opened itself (#993)", async () => {
  const logins = [
    { site: "example.com", username: "ada", code: true, updated_at: "2026-12-20T10:00:00Z" },
    { site: "example.org", username: "mira@agents.test", code: false, own: true, updated_at: "2026-12-20T10:00:00Z" },
  ];
  vi.stubGlobal("fetch", vi.fn(async (url: string) => new Response(JSON.stringify(url.endsWith("/logins") ? logins : []), { status: 200 })));
  renderWithProviders(<AnmeldungenListe agentId="a1" name="Mira" neu={false} onNeu={() => {}} entfernen={() => null} />);
  expect(await screen.findByText("ada · mit Einmalcode")).toBeInTheDocument();
  expect(screen.getByText("mira@agents.test · von Mira angelegt")).toBeInTheDocument();
});
