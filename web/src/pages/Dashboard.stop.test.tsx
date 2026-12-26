import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Dashboard from "./Dashboard";
import { mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const at = "2026-01-01T00:00:00Z";
const base = {
  "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
  "/api/v1/agents": [
    { id: "a1", slug: "runa", display_name: "Runa", status: "working", hired_at: at },
    { id: "a2", slug: "bela", display_name: "Bela", status: "sleeping" },
  ],
  "/api/v1/departments": [],
  "/api/v1/onboarding": { dismissed: true, steps: [] },
  "/api/v1/platform/home-store": { enabled: false },
  "/api/v1/fleet": { fleet_killed: false },
};
const show = () => renderWithProviders(<Dashboard me={testPrincipal()} />);

describe("The emergency stop", () => {
  it("cannot be taken for done when the server refused it, until the next attempt", async () => {
    let answer: unknown = refuse(403, "not your organisation");
    let killed = false;
    const { calls } = mockFetch({
      ...base,
      "POST /api/v1/fleet/kill": () => {
        killed = answer === null;
        return answer ?? {};
      },
      "/api/v1/fleet": () => ({ fleet_killed: killed }),
    });
    show();
    const stop = await screen.findByRole("button", { name: "Notaus" });
    fireEvent.click(stop);
    const alert = await screen.findByRole("alert");
    expect(alert).toHaveTextContent("Der Notaus hat nicht gegriffen, die Agenten laufen weiter: not your organisation");
    // The state is the server's, asked again after the refusal.
    await waitFor(() => expect(calls.filter((c) => c === "GET /api/v1/fleet").length).toBeGreaterThan(1));
    expect(screen.queryByText(/^Flottenweiter Notaus aktiv/)).toBeNull();
    expect(screen.queryByRole("button", { name: "Notaus lösen" })).toBeNull();
    // Something else on the page does not take the message away.
    fireEvent.change(screen.getByRole("searchbox"), { target: { value: "runa" } });
    expect(alert).toBeInTheDocument();
    answer = null;
    fireEvent.click(stop);
    expect(await screen.findByText(/^Flottenweiter Notaus aktiv/)).toBeInTheDocument();
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("still holds when its release was refused, and says so", async () => {
    mockFetch({ ...base, "/api/v1/fleet": { fleet_killed: true }, "POST /api/v1/fleet/resume": refuse(500, "database away") });
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Notaus lösen" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("Der Notaus gilt weiter, das Lösen wurde abgelehnt: database away");
    expect(screen.getByRole("button", { name: "Notaus lösen" })).toBeEnabled();
    expect(screen.queryByRole("button", { name: "Notaus" })).toBeNull();
  });

  it("is shown as in force when it took effect although the answer failed", async () => {
    let killed = false;
    mockFetch({
      ...base,
      "POST /api/v1/fleet/kill": () => {
        killed = true;
        return refuse(502, "gateway");
      },
      "/api/v1/fleet": () => ({ fleet_killed: killed }),
    });
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Notaus" }));
    expect(await screen.findByText(/^Flottenweiter Notaus aktiv/)).toBeInTheDocument();
    expect(screen.queryByRole("alert")).toBeNull();
  });
});

describe("An application", () => {
  it("stays, with the reason in the question, when it could not be rejected", async () => {
    mockFetch({ ...base, "DELETE /api/v1/agents/a2": refuse(409, "a task holds it") });
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Ablehnen" }));
    const ask = screen.getByRole("dialog", { name: "Bela ablehnen?" });
    fireEvent.click(within(ask).getByRole("button", { name: "Ablehnen" }));
    expect(await within(ask).findByRole("alert")).toHaveTextContent("a task holds it");
    expect(screen.getAllByText("Bela").length).toBeGreaterThan(0);
  });
});
