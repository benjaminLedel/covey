import { beforeEach, describe, expect, it } from "vitest";
import { screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import Statistics from "./Statistics";
import { mockFetch, renderWithProviders, useGerman } from "../../test/render";

beforeEach(() => useGerman());

const use = { runs: 12, tokens: 3_400_000, usd: 5.5 };
const full = {
  days: 7,
  orgs: [{ name: "Beispiel GmbH", ...use }, { name: "", personal: true, ...use }],
  agents: [{ id: "a1", name: "Ada", org: "Beispiel GmbH", ...use }],
  heartbeats: { runs: 200, looked: 50 },
  failures: [{ cause: "limit", count: 9, agents: 2 }],
  paused: [{ agent: "Ada", org: "Beispiel GmbH", reason: "the secret gitlab_token is not stored" }],
  waiting: [{ agent: "Bo", org: "Beispiel GmbH", since: new Date(Date.now() - 72 * 3_600_000).toISOString() }],
  queues: [],
  storage: { total_bytes: 0, free_bytes: 0, database_bytes: 1_000_000, store_bytes: 0, homes: [] },
};

describe("Statistics of the installation (#1053)", () => {
  it("shows the figures, and asks again for another period", async () => {
    const { calls } = mockFetch({ "/api/v1/platform/statistics": full });
    renderWithProviders(<Statistics />);
    expect(await screen.findByText("Persönliche Bereiche (zusammen)")).toBeInTheDocument();
    expect(screen.getByText("50 von 200 Läufen (25 %) haben nur nachgesehen.")).toBeInTheDocument();
    expect(screen.getByText("Limit oder Budget erreicht")).toBeInTheDocument();
    expect(screen.getByText("vor 3 Tagen")).toBeInTheDocument();
    expect(screen.queryByText("Volle Warteschlangen")).not.toBeInTheDocument();
    // No disk of ours, no figure about one.
    expect(screen.queryByText("Frei")).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole("button", { name: "30 Tage" }));
    expect(screen.getByRole("button", { name: "30 Tage" })).toHaveAttribute("aria-pressed", "true");
    expect(calls.filter((c) => c.includes("/platform/statistics")).length).toBeGreaterThan(1);
  });

  it("says so when there is nothing to show", async () => {
    mockFetch({
      "/api/v1/platform/statistics": { ...full, orgs: [], agents: [], failures: [], paused: [], waiting: [], heartbeats: { runs: 0, looked: 0 } },
    });
    renderWithProviders(<Statistics />);
    expect(await screen.findByText("Nichts hängt fest.")).toBeInTheDocument();
    expect(screen.getByText("Nichts ist fehlgeschlagen.")).toBeInTheDocument();
  });
});
