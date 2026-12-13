import { describe, it, expect, beforeEach } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { AgentAccessPanel, MetaOnlyNotice, OrgAccessSettings } from "./AgentAccess";
import { canManage, canSecrets, canWork } from "../pages/agent/roles";
import { mockFetch, renderWithProviders, useGerman } from "../test/render";
import type { Agent } from "../api";

/* FR-004: access per agent. The server decides; these tests pin what the
   interface offers for each level, and that the owner's edit reaches it. */

const agent = { id: "aaaa", slug: "assist", display_name: "Assist" } as Agent;
const chart = {
  humans: [{ id: "h1", display_name: "Mia Muster", email: "mia@x" }],
  departments: [{ id: "d1", name: "Vertrieb" }],
  agents: [],
};

describe("roles with access", () => {
  it("lets the access decide where the server sent one", () => {
    expect(canManage("member", "own")).toBe(true);
    expect(canManage("org_admin", "view")).toBe(false);
    expect(canWork("member", "work")).toBe(true);
    expect(canWork("agent_owner", "view")).toBe(false);
    expect(canSecrets("member", "own", "private")).toBe(true);
    expect(canSecrets("member", "own", "org")).toBe(false);
  });
  it("falls back to the org role without access", () => {
    expect(canManage("agent_owner")).toBe(true);
    expect(canWork("auditor")).toBe(false);
  });
});

describe("AgentAccessPanel", () => {
  beforeEach(() => useGerman());

  it("lets the owner grant work to a person and saves it", async () => {
    const { calls } = mockFetch({
      "PUT /api/v1/agents/aaaa/access": { visibility: "private", visibility_level: "view", grants: [] },
      "/api/v1/agents/aaaa/access": {
        model: "scoped", access: "own", break_glass: false, owner_id: "h1",
        visibility: "private", visibility_level: "view", grants: [],
      },
      "/api/v1/org/chart": chart,
    });
    renderWithProviders(<AgentAccessPanel agent={agent} />);

    expect(await screen.findByText(/Dein Zugriff: verwalten/)).toBeInTheDocument();
    await screen.findByRole("option", { name: "Mia Muster" });
    fireEvent.change(screen.getByLabelText("Wen"), { target: { value: "h1" } });
    fireEvent.change(screen.getByLabelText("Stufe"), { target: { value: "work" } });
    fireEvent.click(screen.getByRole("button", { name: "Hinzufügen" }));
    expect(screen.getByRole("listitem")).toHaveTextContent("Mia Muster");
    expect(screen.getByRole("listitem")).toHaveTextContent("beauftragen");
    fireEvent.click(screen.getByRole("button", { name: "Zugriff speichern" }));
    await waitFor(() => expect(calls).toContain("PUT /api/v1/agents/aaaa/access"));
  });

  it("lets the owner hand the agent on, but not to themselves", async () => {
    const { calls } = mockFetch({
      "PUT /api/v1/agents/aaaa/owner": { owner_id: "h2" },
      "/api/v1/agents/aaaa/access": {
        model: "scoped", access: "own", break_glass: false, owner_id: "h1",
        visibility: "private", visibility_level: "view", grants: [],
      },
      "/api/v1/org/chart": { ...chart, humans: [...chart.humans, { id: "h2", display_name: "Kai Klar", email: "kai@x" }] },
    });
    renderWithProviders(<AgentAccessPanel agent={agent} role="member" />);

    const pick = await screen.findByLabelText("Owner übergeben an");
    await within(pick).findByRole("option", { name: "Kai Klar" });
    expect(pick).not.toHaveTextContent("Mia Muster");
    expect(screen.getByText(/behältst danach nur/)).toBeInTheDocument();
    fireEvent.change(pick, { target: { value: "h2" } });
    fireEvent.click(screen.getByRole("button", { name: "Übergeben" }));
    await waitFor(() => expect(calls).toContain("PUT /api/v1/agents/aaaa/owner"));
  });

  it("shows the settings read-only below own and notes the open model", async () => {
    mockFetch({
      "/api/v1/agents/aaaa/access": {
        model: "open", access: "view", break_glass: false,
        visibility: "org", visibility_level: "view", grants: [],
      },
      "/api/v1/org/chart": chart,
    });
    renderWithProviders(<AgentAccessPanel agent={agent} />);

    expect(await screen.findByText(/offene Zugriffsmodell/)).toBeInTheDocument();
    expect(screen.getByLabelText("Sichtbar für")).toBeDisabled();
    expect(screen.queryByRole("button", { name: "Hinzufügen" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Übergeben" })).not.toBeInTheDocument();
    expect(screen.getByText(/Kein Owner/)).toBeInTheDocument();
  });
});

describe("MetaOnlyNotice", () => {
  beforeEach(() => useGerman());

  it("offers break glass to security, with a reason", async () => {
    const { calls } = mockFetch({ "POST /api/v1/agents/aaaa/break-glass": { expires_at: "2026-12-13T00:00:00Z" } });
    renderWithProviders(<MetaOnlyNotice agent={agent} role="security" />);
    const button = screen.getByRole("button", { name: "Zur Untersuchung öffnen" });
    expect(button).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Grund für das Öffnen"), { target: { value: "Vorfall 42" } });
    fireEvent.click(button);
    await waitFor(() => expect(calls).toContain("POST /api/v1/agents/aaaa/break-glass"));
  });

  it("offers nothing to other roles", () => {
    renderWithProviders(<MetaOnlyNotice agent={agent} role="controlling" />);
    expect(screen.queryByRole("button")).not.toBeInTheDocument();
  });

  it("lets org_admin hand on an agent whose owner has left", async () => {
    const { calls } = mockFetch({
      "PUT /api/v1/agents/aaaa/owner": { owner_id: "h1" },
      "/api/v1/org/chart": chart,
    });
    renderWithProviders(<MetaOnlyNotice agent={agent} role="org_admin" />);
    expect(screen.getByText(/Kein Owner/)).toBeInTheDocument();
    await screen.findByRole("option", { name: "Mia Muster" });
    fireEvent.change(screen.getByLabelText("Owner übergeben an"), { target: { value: "h1" } });
    fireEvent.click(screen.getByRole("button", { name: "Übergeben" }));
    await waitFor(() => expect(calls).toContain("PUT /api/v1/agents/aaaa/owner"));
  });
});

describe("OrgAccessSettings", () => {
  beforeEach(() => useGerman());

  it("shows the preview before switching", async () => {
    const { calls } = mockFetch({
      "/api/v1/org/access/preview": {
        changes: [{ human_id: "h1", email: "mia@x", agent_id: "aaaa", agent_name: "Assist", from: "own", to: "view" }],
      },
      "PUT /api/v1/org/access": { model: "scoped", private_agents: "nobody", private_agent_max: 3, private_agent_budget_usd: 0 },
      "/api/v1/org/access": { model: "open", private_agents: "nobody", private_agent_max: 3, private_agent_budget_usd: 0 },
    });
    renderWithProviders(<OrgAccessSettings isAdmin />);

    fireEvent.click(await screen.findByRole("button", { name: "Umstellung auf eingeschränkt prüfen" }));
    expect(await screen.findByText(/mia@x · Assist: verwalten → ansehen/)).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Auf eingeschränkt umstellen" }));
    await waitFor(() => expect(calls).toContain("PUT /api/v1/org/access"));
  });
});
