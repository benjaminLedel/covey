import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import ApiKeys from "./ApiKeys";
import { control, mockFetch, refuse, renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());

const key = (extra = {}) => ({
  id: "k1",
  name: "Pipeline",
  prefix: "cov_ab",
  created_at: "2026-01-02T10:00:00Z",
  last_used_at: null,
  expires_at: null,
  org_id: "o1",
  org_name: "Example",
  ...extra,
});

const oneSeat = [{ org_id: "o1", org_name: "Example", role: "org_admin", active: true }];

describe("API keys", () => {
  it("shows a new token once and takes it off the page when it is noted", async () => {
    let keys: unknown[] = [];
    const { sent } = mockFetch({
      "/api/v1/auth/memberships": oneSeat,
      "/api/v1/auth/api-keys": () => keys,
      "POST /api/v1/auth/api-keys": () => {
        keys = [key()];
        return { ...key(), token: "cov_abcdef" };
      },
    });
    renderWithProviders(<ApiKeys />);
    expect(await screen.findByText("Noch kein Schlüssel.")).toBeInTheDocument();
    const create = screen.getByRole("button", { name: "Schlüssel erzeugen" });
    expect(create).toBeDisabled();
    fireEvent.change(control("Name"), { target: { value: "  Pipeline " } });
    fireEvent.change(control(/Läuft ab/), { target: { value: "30" } });
    fireEvent.click(create);

    expect(await screen.findByText("cov_abcdef")).toBeInTheDocument();
    expect(sent).toEqual([{ method: "POST", path: "/auth/api-keys", body: { name: "Pipeline", expires_in_days: 30 } }]);
    fireEvent.click(screen.getByRole("button", { name: "Verstanden" }));
    expect(screen.queryByText("cov_abcdef")).toBeNull();
    expect(await screen.findByText("Pipeline")).toBeInTheDocument();
  });

  it("gives a rotated Claude Code key back as the line to paste", async () => {
    mockFetch({
      "/api/v1/auth/memberships": oneSeat,
      "/api/v1/auth/api-keys": [key({ scope: "handover" })],
      "POST /api/v1/auth/api-keys/k1/rotate": { ...key({ scope: "handover" }), token: "covey_new" },
    });
    renderWithProviders(<ApiKeys />);
    expect(await screen.findByText("Nur Aufgaben übergeben")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Rotieren" }));
    fireEvent.click(screen.getByRole("button", { name: "Rotieren" }));
    expect(await screen.findByText(/^claude mcp add .*Bearer covey_new"$/)).toBeInTheDocument();
  });

  it("revokes only after the second click", async () => {
    let keys = [key()];
    const { sent } = mockFetch({
      "/api/v1/auth/memberships": oneSeat,
      "/api/v1/auth/api-keys": () => keys,
      "DELETE /api/v1/auth/api-keys/k1": () => {
        keys = [];
        return { revoked: true };
      },
    });
    renderWithProviders(<ApiKeys />);
    fireEvent.click(await screen.findByRole("button", { name: "Widerrufen" }));
    expect(screen.getByText(/Diesen Schlüssel widerrufen\?/)).toBeInTheDocument();
    expect(sent).toEqual([]);
    fireEvent.click(screen.getByRole("button", { name: "Widerrufen" }));
    expect(await screen.findByText("Noch kein Schlüssel.")).toBeInTheDocument();
    expect(sent).toEqual([{ method: "DELETE", path: "/auth/api-keys/k1", body: undefined }]);
  });

  it("says after a rotation that the old token has stopped, and can be backed out of", async () => {
    const { sent } = mockFetch({
      "/api/v1/auth/memberships": oneSeat,
      "/api/v1/auth/api-keys": [key()],
      "POST /api/v1/auth/api-keys/k1/rotate": { ...key(), token: "cov_new" },
    });
    renderWithProviders(<ApiKeys />);
    fireEvent.click(await screen.findByRole("button", { name: "Rotieren" }));
    fireEvent.click(screen.getByRole("button", { name: "Abbrechen" }));
    expect(sent).toEqual([]);
    fireEvent.click(screen.getByRole("button", { name: "Rotieren" }));
    fireEvent.click(screen.getByRole("button", { name: "Rotieren" }));
    expect(await screen.findByText("cov_new")).toBeInTheDocument();
    expect(screen.getByText(/das alte funktioniert nicht mehr/)).toBeInTheDocument();
  });

  it("keeps the key and says why when the server refuses", async () => {
    mockFetch({
      "/api/v1/auth/memberships": oneSeat,
      "/api/v1/auth/api-keys": [key()],
      "DELETE /api/v1/auth/api-keys/k1": refuse(403, "a key may not revoke keys"),
    });
    renderWithProviders(<ApiKeys />);
    fireEvent.click(await screen.findByRole("button", { name: "Widerrufen" }));
    fireEvent.click(screen.getByRole("button", { name: "Widerrufen" }));
    expect(await screen.findByText(/a key may not revoke keys/)).toBeInTheDocument();
    expect(screen.getByText("Pipeline")).toBeInTheDocument();
  });

  it("names the organisation of a key only where the account has more than one", async () => {
    let seats = oneSeat;
    mockFetch({ "/api/v1/auth/memberships": () => seats, "/api/v1/auth/api-keys": [key({ expires_at: "2020-01-01T00:00:00Z" })] });
    const first = renderWithProviders(<ApiKeys />);
    expect(await screen.findByText("Abgelaufen")).toBeInTheDocument();
    expect(screen.queryByText("Example")).toBeNull();
    first.unmount();
    seats = [...oneSeat, { org_id: "o2", org_name: "Other", role: "auditor", active: false }];
    renderWithProviders(<ApiKeys />);
    await waitFor(() => expect(screen.getByText("Example")).toBeInTheDocument());
  });
});
