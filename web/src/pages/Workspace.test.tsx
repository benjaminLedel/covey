import { beforeEach, describe, expect, it } from "vitest";
import { cleanup, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import type { Workspace as Space } from "../api";
import AccountSettings from "../components/AccountSettings";
import WorkspaceNotice from "../components/WorkspaceNotice";
import { usedPercent } from "../personal";
import { areaGroups } from "../places";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";
import Platform from "./Platform";
import Workspace from "./Workspace";

const space: Space = {
  owner: "ada@example.org", enabled: true, connected: true, open: true,
  limit_usd: 20, spent_usd: 5, renews_at: "2027-01-01T00:00:00Z", max_agents: 3,
  inspections: [{ id: "i", inspector: "ops@example.org", reason: "Verdacht auf Missbrauch", created_at: "2026-12-20T10:00:00Z", expires_at: "2026-12-20T11:00:00Z" }],
};
const me = { ...testPrincipal(), Personal: true };

describe("personal workspace", () => {
  beforeEach(() => useGerman());

  it("shows what is used and who looked in", async () => {
    mockFetch({ "/api/v1/me/workspace": space, "/api/v1/agents": [{ id: "a" }] });
    renderWithProviders(<Workspace />);
    expect(await screen.findByText(/^25 % verbraucht/)).toBeInTheDocument();
    expect(document.body.textContent).not.toMatch(/[$€]/);
    expect(screen.getByText("Verdacht auf Missbrauch")).toBeInTheDocument();
    expect(await screen.findByText(/1 von 3 Agenten/)).toBeInTheDocument();
  });

  it("rounds the share without hiding the first use or the last rest", () => {
    const share = (spent_usd: number, limit_usd = 50) => usedPercent({ ...space, spent_usd, limit_usd });
    expect([share(0), share(0.02), share(49.9), share(50), share(51), share(1, 0)]).toEqual([0, 1, 99, 100, 100, 0]);
  });

  it("leads from one's own settings to the usage, in a workspace only", async () => {
    const { calls } = mockFetch({ "/api/v1/me/workspace": space });
    const own = renderWithProviders(<AccountSettings me={me} part="account" />);
    expect(await screen.findByRole("link", { name: "Verbrauch ansehen" })).toHaveAttribute("href", "/workspace");
    expect(screen.getByText(/^25 % verbraucht/)).toBeInTheDocument();
    own.unmount();
    calls.length = 0;
    renderWithProviders(<AccountSettings me={testPrincipal()} part="account" />);
    expect(screen.queryByRole("link", { name: "Verbrauch ansehen" })).not.toBeInTheDocument();
    expect(calls.join()).not.toContain("/me/workspace");
  });

  it("says why the agents wait, and nothing while they need not", async () => {
    mockFetch({ "/api/v1/me/workspace": { ...space, open: false, spent_usd: 20 }, "/api/v1/auth/memberships": [] });
    const used = renderWithProviders(<WorkspaceNotice me={me} onLeave={() => {}} />);
    expect(await screen.findByText(/Am 1\. Januar geht es weiter/)).toBeInTheDocument();
    used.unmount();
    mockFetch({ "/api/v1/me/workspace": { ...space, open: false, limit_usd: 0 }, "/api/v1/auth/memberships": [] });
    renderWithProviders(<WorkspaceNotice me={me} onLeave={() => {}} />);
    const closed = await screen.findByText(/noch kein Betrag freigegeben/);
    expect(closed).toBeInTheDocument();
    cleanup();
    // An amount alone opens nothing: what is missing is named.
    mockFetch({ "/api/v1/me/workspace": { ...space, open: false, connected: false }, "/api/v1/auth/memberships": [] });
    renderWithProviders(<WorkspaceNotice me={me} onLeave={() => {}} />);
    expect(await screen.findByText(/noch keinen Modellzugang/)).toBeInTheDocument();
  });

  it("offers an upgrade only where somebody reads the request (#1000)", async () => {
    mockFetch({ "/api/v1/me/workspace": space, "/api/v1/agents": [] });
    const closed = renderWithProviders(<Workspace />);
    expect(await screen.findByText(/verbraucht/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Anfrage senden" })).not.toBeInTheDocument();
    closed.unmount();

    let asked = false;
    const { calls } = mockFetch({
      "/api/v1/me/workspace": () => ({ ...space, upgrade: true, ...(asked && { upgrade_at: "2026-12-28T10:00:00Z" }) }),
      "/api/v1/agents": [],
      "POST /api/v1/me/workspace/upgrade": () => {
        asked = true;
        return { ok: true };
      },
    });
    renderWithProviders(<Workspace />);
    await userEvent.type(await screen.findByLabelText(/Was brauchst du/), "Fünf Agenten");
    await userEvent.click(screen.getByRole("button", { name: "Anfrage senden" }));
    expect(await screen.findByText(/28\. Dezember unterwegs/)).toBeInTheDocument();
    expect(calls).toContain("POST /api/v1/me/workspace/upgrade");
  });

  it("has none of an organisation's settings", () => {
    const to = areaGroups(me, "tech").flatMap((g) => g.areas.map((a) => a.to));
    expect(to).toEqual(["/workspace", "/targets", "/secrets"]);
    expect(areaGroups(testPrincipal(), "tech").flatMap((g) => g.areas.map((a) => a.to))).toContain("/guardrails");
  });

  it("keeps the personal subscription separate when sharing access with other workspaces", async () => {
    const { sent } = mockFetch({
      "/api/v1/platform/settings": [
        { key: "personal.access", value: "subscription", default: "anthropic" },
        { key: "personal.claude_subscription", value: "", default: "", secret: true, set: true },
        { key: "personal.shared_claude_subscription", value: "", default: "", secret: true },
      ],
      "/api/v1/platform/workspaces": [],
      "PUT /api/v1/platform/settings/personal.shared_claude_subscription": {},
      "PUT /api/v1/platform/settings/personal.access": {},
    });
    renderWithProviders(<Platform me={testPrincipal("org_admin", "system_admin")} />, { route: "/workspaces" });
    const select = await screen.findByLabelText("Dienst");
    const save = screen.getByRole("button", { name: "Speichern" });
    const input = screen.getByLabelText("Token");
    expect(select).toHaveValue("subscription");
    expect(input).toHaveAttribute("placeholder", expect.stringContaining("Hinterlegt"));
    await userEvent.type(input, "sk-ant-oat01-private");
    await userEvent.selectOptions(select, "Gemeinsames Claude-Abo");
    expect(screen.getByText(/ausdrückliche Freigabe von Anthropic/)).toBeInTheDocument();
    expect(input).toHaveValue("");
    expect(input).toHaveAttribute("type", "password");
    expect(input).toHaveAttribute("placeholder", "sk-ant-oat…");
    expect(save).toBeDisabled();
    expect(sent).toEqual([]);
    await userEvent.type(input, " sk-ant-oat01-shared ");
    await userEvent.click(save);
    await waitFor(() => expect(sent).toEqual([
      { method: "PUT", path: "/platform/settings/personal.shared_claude_subscription", body: { value: "sk-ant-oat01-shared" } },
      { method: "PUT", path: "/platform/settings/personal.access", body: { value: "shared_subscription" } },
    ]));
    await waitFor(() => expect(input).toHaveValue(""));
  });

  it("takes another service with its price, and keeps a token from a new address (#952)", async () => {
    const { calls } = mockFetch({
      "/api/v1/platform/settings": [
        { key: "personal.access", value: "endpoint", default: "anthropic" },
        { key: "personal.endpoint_url", value: "https://models.example.org", default: "" },
        { key: "personal.endpoint_model", value: "gemma", default: "" },
        { key: "personal.endpoint_price_in", value: "0", default: "" },
        { key: "personal.endpoint_price_out", value: "0", default: "" },
        { key: "personal.endpoint_token", value: "", default: "", set: true },
      ],
      "/api/v1/platform/workspaces": [],
      "PUT /api/v1/platform/settings/personal.endpoint_token": {},
      "PUT /api/v1/platform/settings/personal.endpoint_url": {},
      "PUT /api/v1/platform/settings/personal.endpoint_model": {},
      "PUT /api/v1/platform/settings/personal.endpoint_price_in": {},
      "PUT /api/v1/platform/settings/personal.endpoint_price_out": {},
      "PUT /api/v1/platform/settings/personal.access": {},
    });
    renderWithProviders(<Platform me={testPrincipal("org_admin", "system_admin")} />, { route: "/workspaces" });
    const save = await screen.findByRole("button", { name: "Speichern" });
    expect(save).toBeDisabled();
    expect(screen.getByLabelText("Token")).toHaveAttribute("placeholder", expect.stringContaining("Hinterlegt"));
    await userEvent.type(screen.getByLabelText("Adresse"), "/v2");
    expect(screen.getByLabelText("Token")).not.toHaveAttribute("placeholder", expect.stringContaining("Hinterlegt"));
    await userEvent.click(save);
    await waitFor(() => expect(calls.filter((c) => c.startsWith("PUT")).at(-1)).toBe("PUT /api/v1/platform/settings/personal.access"));
    expect(calls).toContain("PUT /api/v1/platform/settings/personal.endpoint_token");

    // Seven AI: address and model are known, token and price are not.
    await userEvent.selectOptions(screen.getByLabelText("Dienst"), "Seven AI");
    expect(screen.queryByLabelText("Adresse")).not.toBeInTheDocument();
    expect(screen.getByLabelText("Modell")).toHaveValue("gemma-4-26B-A4B-it");
    expect(screen.getByRole("button", { name: "Speichern" })).toBeDisabled();
  });

  it("says that the amount for all is used up, and lets the operator set it (#1002)", async () => {
    mockFetch({ "/api/v1/me/workspace": { ...space, open: false, full: true }, "/api/v1/auth/memberships": [], "/api/v1/agents": [] });
    const own = renderWithProviders(<Workspace />);
    expect(await screen.findByText(/für alle kostenlosen Workspaces ist diesen Monat aufgebraucht/)).toBeInTheDocument();
    own.unmount();

    const { sent } = mockFetch({
      "/api/v1/platform/settings": [
        { key: "personal.workspaces", value: "on", default: "on" },
        { key: "personal.limit_usd", value: "50", default: "0" },
        { key: "personal.total_limit_usd", value: "", default: "" },
      ],
      "/api/v1/platform/workspaces": [],
      "/api/v1/platform/workspaces/total": { limit_usd: null, spent_usd: 12 },
      "PUT /api/v1/platform/settings/personal.total_limit_usd": {},
    });
    renderWithProviders(<Platform me={testPrincipal("org_admin", "system_admin")} />, { route: "/workspaces" });
    expect(await screen.findByText(/12.*in diesem Monat verbraucht/)).toBeInTheDocument();
    const total = screen.getByLabelText("Limit für alle zusammen");
    await userEvent.type(total, "1000{Enter}");
    await waitFor(() =>
      expect(sent).toEqual([{ method: "PUT", path: "/platform/settings/personal.total_limit_usd", body: { value: "1000" } }]),
    );
  });

  it("asks the operator for a reason before opening one", async () => {
    const { calls } = mockFetch({
      "/api/v1/platform/settings": [
        { key: "personal.workspaces", value: "on", default: "on" },
        { key: "personal.limit_usd", value: "0", default: "0" },
        { key: "personal.anthropic_api_key", value: "", default: "", set: true },
      ],
      "/api/v1/platform/workspaces": [
        { org_id: "o1", account_id: "x", email: "ada@example.org", display_name: "Ada", agents: 2, spent_usd: 1, limit_usd: null },
      ],
      "PATCH /api/v1/platform/workspaces/o1": { ok: true },
      "POST /api/v1/platform/workspaces/o1/inspection": { id: "i" },
      "POST /api/v1/auth/switch-org": {},
    });
    renderWithProviders(<Platform me={testPrincipal("org_admin", "system_admin")} />, { route: "/workspaces" });
    const own = await screen.findByLabelText("Limit für Ada");
    await userEvent.type(own, "15{Enter}");
    await waitFor(() => expect(calls).toContain("PATCH /api/v1/platform/workspaces/o1"));
    await userEvent.click(screen.getByRole("button", { name: "Hineinsehen" }));
    const go = screen.getByRole("button", { name: "Workspace öffnen" });
    expect(go).toBeDisabled();
    await userEvent.type(screen.getByLabelText("Grund"), "Verdacht auf Missbrauch");
    await userEvent.click(go);
    await waitFor(() => expect(calls).toContain("POST /api/v1/auth/switch-org"));
  });
});
