import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import { HireDialog } from "./HireDialog";
import type { Agent } from "../api";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());

const agent = { id: "a1", slug: "runa", display_name: "Runa", job_title: "Bookkeeper", runtime: "claude-code", budget_usd: 25, supervisor_id: "h1", department_id: "d1" } as unknown as Agent;
const base = {
  "/api/v1/org/chart": { humans: [{ id: "h1", display_name: "Ada" }], agents: [], departments: [{ id: "d1", name: "Finance" }] },
  "/api/v1/agents/a1/systems": [
    { name: "jira", label: "Jira", access: true, enabled: false, scopes: ["read"] },
    { name: "mail", label: "Mail", access: true, enabled: true },
    { name: "wiki", label: "Wiki", access: false, enabled: true },
  ],
};

describe("Hiring", () => {
  it("shows what takes effect: whom it reports to, what it may spend, which access is still open", async () => {
    mockFetch(base);
    renderWithProviders(<HireDialog agent={agent} onClose={() => {}} />);
    expect(await screen.findByText("Ada")).toBeInTheDocument();
    expect(screen.getByText("Finance")).toBeInTheDocument();
    expect(screen.getByText("25,00 $")).toBeInTheDocument();
    expect((await screen.findByText("Jira")).closest("li")).toHaveTextContent("Jira read" + "noch nicht freigegeben");
    expect(screen.getByText("Mail").closest("li")).toHaveTextContent(/^Mail$/);
    expect(screen.queryByText("Wiki")).toBeNull();
  });

  it.each(["/api/v1/agents/a1/systems", "/api/v1/org/chart"])("lets nobody hire on what could not be loaded (%s)", async (path) => {
    const { sent } = mockFetch({ ...base, [path]: refuse(500, "database away") });
    renderWithProviders(<HireDialog agent={agent} onClose={() => {}} />);
    expect(await screen.findByRole("alert")).toHaveTextContent("konnten nicht geladen werden (database away)");
    expect(screen.queryByText(/^keine —/)).toBeNull();
    const hire = screen.getByRole("button", { name: /instellen/ });
    expect(hire).toBeDisabled();
    fireEvent.click(hire);
    expect(sent).toEqual([]);
  });

  it("can hire an agent that asks for no system", async () => {
    mockFetch({ ...base, "/api/v1/agents/a1/systems": null });
    renderWithProviders(<HireDialog agent={agent} onClose={() => {}} />);
    expect(await screen.findByText(/^keine —/)).toBeInTheDocument();
    await waitFor(() => expect(screen.getByRole("button", { name: /instellen/ })).toBeEnabled());
  });

  it("stays open with the reason when the server refuses, and closes once hired", async () => {
    let no = true;
    const { sent } = mockFetch({ ...base, "POST /api/v1/agents/a1/hire": () => (no ? refuse(409, "no supervisor") : { ...agent, hired_at: "2026-01-01T00:00:00Z" }) });
    const onClose = vi.fn();
    const onHired = vi.fn();
    renderWithProviders(<HireDialog agent={agent} onClose={onClose} onHired={onHired} />);
    const hire = screen.getByRole("button", { name: /instellen/ });
    await waitFor(() => expect(hire).toBeEnabled());
    fireEvent.click(hire);
    expect(await screen.findByText("no supervisor")).toBeInTheDocument();
    expect(onClose).not.toHaveBeenCalled();
    no = false;
    fireEvent.click(hire);
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    expect(onHired).toHaveBeenCalledWith(expect.objectContaining({ id: "a1" }));
    expect(sent.map((s) => s.path)).toEqual(["/agents/a1/hire", "/agents/a1/hire"]);
  });
});
