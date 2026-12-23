import { beforeEach, describe, expect, it } from "vitest";
import { screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";
import Guardrails from "../pages/Guardrails";
import { ConfigSourceNotice, ConfigSourceSettings } from "./ConfigSource";

// An organisation managed from a repository (#915): the pages say so, offer no
// change, and an org_admin finds the way out.

const MANAGED = {
  managed: true, mine: false, key_gone: false,
  repository: "https://git.example.org/acme/covey-config", since: "2026-12-01T00:00:00Z",
};
const RULE = { id: "r1", scope_level: "global", rule_type: "deny_system", pattern: "jira", params: {}, enabled: true, created_at: "2026-01-01T00:00:00Z" };

describe("ConfigSource", () => {
  beforeEach(() => useGerman());

  it("verweist auf den Konfigurationsseiten auf das Repository, sonst nicht", async () => {
    mockFetch({ "/api/v1/org/config-source": MANAGED });
    const { unmount } = renderWithProviders(<ConfigSourceNotice />, { route: "/guardrails" });
    expect(await screen.findByRole("link")).toHaveAttribute("href", MANAGED.repository);
    unmount();
    renderWithProviders(<><ConfigSourceNotice /><ConfigSourceSettings /></>, { route: "/costs" });
    expect(await screen.findByText("Konfiguration aus einem Repository")).toBeInTheDocument();
    expect(screen.queryByRole("note")).toBeNull();
  });

  it("bietet keine Änderung an, solange die Konfiguration gesperrt ist", async () => {
    const routes = { "/api/v1/guardrails": [RULE], "/api/v1/agents": [] };
    mockFetch({ ...routes, "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false } });
    const { unmount } = renderWithProviders(<Guardrails me={testPrincipal()} />);
    await screen.findByText("jira");
    const offen = screen.getAllByRole("button").length;
    unmount();
    mockFetch({ ...routes, "/api/v1/org/config-source": MANAGED });
    const { qc } = renderWithProviders(<Guardrails me={testPrincipal()} />);
    await screen.findByText("jira");
    await expect.poll(() => qc.getQueryData(["config-source"])).toBeTruthy();
    await expect.poll(() => screen.queryAllByRole("button").length).toBeLessThan(offen);
  });

  it("öffnet erst nach einer Rückfrage", async () => {
    const { calls } = mockFetch({
      "/api/v1/org/config-source": MANAGED,
      "DELETE /api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
    });
    renderWithProviders(<ConfigSourceSettings />);
    await userEvent.click(await screen.findByRole("button", { name: "Hier zum Bearbeiten öffnen" }));
    expect(calls.some((c) => c.startsWith("DELETE"))).toBe(false);
    await userEvent.click(screen.getAllByRole("button", { name: "Hier zum Bearbeiten öffnen" }).at(-1)!);
    await expect.poll(() => calls.some((c) => c.startsWith("DELETE"))).toBe(true);
  });
});
