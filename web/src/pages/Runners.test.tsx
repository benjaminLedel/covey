import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Runners from "./Runners";
import { mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const ago = (minutes: number) => new Date(Date.now() - minutes * 60_000).toISOString();
const runner = (id: string, extra = {}) => ({ id, kind: "remote", name: id, created_at: ago(5000), ...extra });
const live = (extra = {}) => ({ connected: true, protocol: 3, sandboxes: 1, outdated: false, ...extra });
const base = {
  "/api/v1/runners": [runner("alpha", { live: live() })],
  "/api/v1/runners/health": { ready: true, problems: [] },
  "/api/v1/runners/registration-tokens": [],
  "/api/v1/platform/home-store": { enabled: false, bytes: 0, logical_bytes: 0, agents: 0 },
};
const row = async (name: string) => (await screen.findByRole("link", { name })).closest("tr") as HTMLElement;

describe("Runners", () => {
  it("tells a paused, a silent and an absent host apart", async () => {
    mockFetch({
      ...base,
      "/api/v1/runners": [
        runner("paused", { paused_at: ago(120), live: live() }),
        runner("silent", { live: live({ unresponsive: true, outdated: true }) }),
        runner("gone", { last_seen_at: ago(3 * 24 * 60) }),
        runner("full", { live: live({ sandboxes: 2, max_sandboxes: 4 }), capacity: { sandboxes: 2, total_bytes: 1000, free_bytes: 50, measured_at: ago(20) } }),
      ],
    });
    renderWithProviders(<Runners me={testPrincipal()} />);
    // Somebody wanted the pause: it stands before the open connection.
    expect(await row("paused")).toHaveTextContent("pausiertseit vor 2 h");
    expect(await row("paused")).not.toHaveTextContent("verbunden");
    expect(await row("silent")).toHaveTextContent("antwortet nicht");
    expect(await row("silent")).toHaveTextContent("veraltetes Protokoll");
    expect(await row("gone")).toHaveTextContent("offlinezuletzt gesehen vor 3 Tagen");
    expect(await row("full")).toHaveTextContent("2 von 4");
    expect(await row("full")).toHaveTextContent("Stand: vor 20 min");
  });

  it("pauses a host from its row", async () => {
    let paused: string | undefined;
    const { sent } = mockFetch({
      ...base,
      "/api/v1/runners": () => [runner("alpha", { live: live(), paused_at: paused })],
      "PATCH /api/v1/runners/alpha": () => {
        paused = ago(0);
        return {};
      },
    });
    renderWithProviders(<Runners me={testPrincipal("agent_owner")} />);
    fireEvent.click(within(await row("alpha")).getByRole("button", { name: "Pausieren" }));
    expect(await screen.findByText("pausiert")).toBeInTheDocument();
    expect(within(await row("alpha")).getByRole("button", { name: "Fortsetzen" })).toBeInTheDocument();
    expect(sent).toEqual([{ method: "PATCH", path: "/runners/alpha", body: { paused: true } }]);
  });

  it("says why a host, a token or the store stays as it is", async () => {
    mockFetch({
      ...base,
      "/api/v1/runners": [runner("alpha", { live: live() }), runner("beta", { live: live() })],
      "/api/v1/runners/registration-tokens": [{ id: "t1", description: "", created_at: ago(1), expires_at: ago(-60) }],
      "/api/v1/platform/home-store": { enabled: true, bytes: 1000, logical_bytes: 5000, agents: 2 },
      "PATCH /api/v1/runners/beta": refuse(403, "may not pause"),
      "POST /api/v1/runners/registration-tokens/t1/revoke": refuse(500, "could not revoke"),
      "POST /api/v1/runners/registration-tokens": refuse(500, "no token now"),
      "POST /api/v1/platform/home-store/cleanup?preview=true": refuse(409, "a cleanup is running"),
    });
    renderWithProviders(<Runners me={testPrincipal()} />);
    const beta = await row("beta");
    fireEvent.click(within(beta).getByRole("button", { name: "Pausieren" }));
    expect(await within(beta).findByRole("alert")).toHaveTextContent("may not pause");
    expect(within(await row("alpha")).queryByRole("alert")).toBeNull();
    fireEvent.click(await screen.findByRole("button", { name: "Widerrufen" }));
    expect(await screen.findByText("could not revoke")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Registrierungs-Token erzeugen" }));
    expect(await screen.findByText("no token now")).toBeInTheDocument();
    fireEvent.click(await screen.findByRole("button", { name: "Vorschau" }));
    expect(await screen.findByText("a cleanup is running")).toBeInTheDocument();
  });

  it("gives a command that can be pasted with the new token, and takes a token back", async () => {
    let tokens: Record<string, unknown>[] = [{ id: "old", description: "", created_at: ago(9000), expires_at: ago(8000) }];
    const { sent } = mockFetch({
      ...base,
      "/api/v1/runners/registration-tokens": () => tokens,
      "POST /api/v1/runners/registration-tokens/new/revoke": () => {
        tokens = tokens.map((x) => (x.id === "new" ? { ...x, revoked_at: ago(0) } : x));
        return { ok: true };
      },
      "POST /api/v1/runners/registration-tokens": () => {
        tokens = [...tokens, { id: "new", description: "", created_at: ago(0), expires_at: ago(-60) }];
        return { token: "cov-reg-1" };
      },
    });
    renderWithProviders(<Runners me={testPrincipal()} />);
    expect(await screen.findByText("abgelaufen")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Widerrufen" })).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Registrierungs-Token erzeugen" }));
    expect(await screen.findByText(`covey-runner register --url ${window.location.origin} --token cov-reg-1`)).toBeInTheDocument();
    fireEvent.click(await screen.findByRole("button", { name: "Widerrufen" }));
    expect(await screen.findByText("widerrufen")).toBeInTheDocument();
    expect(sent.at(-1)?.path).toBe("/runners/registration-tokens/new/revoke");
  });

  it("cleans the store only after a preview that found something, and a question", async () => {
    const { sent } = mockFetch({
      ...base,
      "/api/v1/platform/home-store": { enabled: true, bytes: 1000, logical_bytes: 5000, agents: 2 },
      "POST /api/v1/platform/home-store/cleanup?preview=true": { snapshots: 1, blocks_removed: 7, freed_bytes: 100, preview: true },
      "POST /api/v1/platform/home-store/cleanup?preview=false": { snapshots: 1, blocks_removed: 7, freed_bytes: 100, preview: false },
    });
    const ask = vi.fn(() => false);
    vi.stubGlobal("confirm", ask);
    renderWithProviders(<Runners me={testPrincipal()} />);
    const clean = await screen.findByRole("button", { name: "Jetzt aufräumen" });
    expect(screen.getByText(/der Speicher hält sie 5\.0× kleiner/)).toBeInTheDocument();
    expect(clean).toBeDisabled();
    fireEvent.click(screen.getByRole("button", { name: "Vorschau" }));
    expect(await screen.findByText(/^Es würden 7 Blöcke wegfallen/)).toBeInTheDocument();
    fireEvent.click(clean);
    expect(ask).toHaveBeenCalledOnce();
    expect(sent).toHaveLength(1);
    ask.mockReturnValue(true);
    fireEvent.click(clean);
    expect(await screen.findByText(/^7 Blöcke entfernt/)).toBeInTheDocument();
    // What was just cleaned needs a preview of its own again.
    expect(clean).toBeDisabled();
  });

  it("names what stands between the organisation and a running sandbox", async () => {
    mockFetch({ ...base, "/api/v1/runners/health": { ready: false, problems: ["image base:1 cannot be pulled"] } });
    renderWithProviders(<Runners me={testPrincipal()} />);
    expect(await screen.findByRole("status")).toHaveTextContent("image base:1 cannot be pulled");
  });

  it("asks for no tokens and offers no change for a role that may not manage", async () => {
    const { calls } = mockFetch(base);
    renderWithProviders(<Runners me={testPrincipal("auditor")} />);
    expect(within(await row("alpha")).queryByRole("button")).toBeNull();
    expect(screen.queryByRole("button", { name: "Registrierungs-Token erzeugen" })).toBeNull();
    await waitFor(() => expect(calls).toContain("GET /api/v1/runners/health"));
    expect(calls).not.toContain("GET /api/v1/runners/registration-tokens");
  });
});
