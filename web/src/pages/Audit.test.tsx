import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, within } from "@testing-library/react";
import Audit from "./Audit";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());

const entry = (id: number, method: string, path: string, status: number, actor = "ada@example.org") => ({
  id, method, path: `/api/v1${path}`, status, actor_email: actor, actor_role: "org_admin", created_at: "2026-03-02T10:00:00Z",
});
const base = {
  "/api/v1/audit": [entry(1, "DELETE", "/guardrails/7", 200), entry(2, "PATCH", "/users/9", 403, "grace@example.org")],
  "/api/v1/audit/conversations": { conversations: [], legacy: [] },
};
const rows = () => within(screen.getByRole("table")).getAllByRole("row").slice(1).map((r) => r.textContent);

describe("The audit trail", () => {
  it("narrows to what was refused and to a person", async () => {
    mockFetch(base);
    renderWithProviders(<Audit />);
    await screen.findByText("/guardrails/7");
    expect(rows()).toHaveLength(2);
    fireEvent.click(screen.getByRole("checkbox"));
    expect(rows()).toEqual([expect.stringMatching(/grace@example\.org.*PATCH\/users\/9403$/)]);
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.change(screen.getByRole("textbox"), { target: { value: " ADA " } });
    expect(rows()).toEqual([expect.stringContaining("/guardrails/7")]);
  });

  it("shows the conversations only to roles the server gives them to", async () => {
    mockFetch({ ...base, "/api/v1/audit/conversations": refuse(403, "no") });
    const { unmount } = renderWithProviders(<Audit />);
    await screen.findByText("/guardrails/7");
    expect(screen.queryByRole("button", { name: "Gespräche" })).toBeNull();
    unmount();
    mockFetch(base);
    renderWithProviders(<Audit />);
    expect(await screen.findByRole("button", { name: "Gespräche" })).toBeInTheDocument();
  });

  it("says that it could not be read instead of showing an empty trail", async () => {
    mockFetch({ ...base, "/api/v1/audit": refuse(500, "database is away") });
    renderWithProviders(<Audit />);
    expect(await screen.findByText("database is away")).toBeInTheDocument();
    expect(screen.queryByText("Noch keine Verwaltungshandlungen.")).toBeNull();
    expect(screen.queryByText(/Eintr/)).toBeNull();
  });
});
