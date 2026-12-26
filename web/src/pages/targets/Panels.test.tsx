import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, within } from "@testing-library/react";
import { CatalogTab } from "./Catalog";
import { TeamsAppPanel } from "./TeamsApp";
import { TeamsUserPanel } from "./TeamsUser";
import { mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../../test/render";

beforeEach(() => useGerman());

const agents = [{ id: "a1", slug: "ada", display_name: "Ada" }];

describe("Connections that cannot be taken back", () => {
  it("says why a plugin from the catalogue stays", async () => {
    mockFetch({
      "/api/v1/marketplace": { enabled: true, entries: [{ name: "shelf", label: "Shelf", description: "", kind: "wasm", publisher: "Example", homepage: "", license: "", version: "1.0.0", installed: true, installed_version: "1.0.0", update_available: false }] },
      "DELETE /api/v1/targets/shelf": refuse(409, "an agent uses it"),
    });
    renderWithProviders(<CatalogTab canEdit query="" />);
    fireEvent.click(await screen.findByRole("button", { name: "Deinstallieren" }));
    const dialog = screen.getByRole("dialog");
    fireEvent.click(within(dialog).getByRole("button", { name: "Deinstallieren" }));
    expect(await within(dialog).findByRole("alert")).toHaveTextContent("an agent uses it");
  });

  it("says why the Teams bot stays and why a channel keeps its agent", async () => {
    mockFetch({
      "/api/v1/teamsapp/channels": [{ team: "Shop", channel: "Orders", channel_id: "c1" }, { team: "Shop", channel: "Returns", channel_id: "c2" }],
      "/api/v1/agents": agents,
      "/api/v1/teamsapp": { available: true, site_configured: true, bot: { id: "b1", name: "Bot", app_id: "x", tenant_id: "y", sso_connection: "" } },
      "DELETE /api/v1/teamsapp/bot": refuse(500, "bot is locked"),
      "PUT /api/v1/teamsapp/channel-agent": refuse(404, "channel is gone"),
    });
    renderWithProviders(<TeamsAppPanel me={testPrincipal()} />);
    fireEvent.click(await screen.findByRole("button", { name: "Bot entfernen" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("bot is locked");
    fireEvent.click(screen.getByRole("button", { name: "Kanäle" }));
    const row = (await screen.findByText("Shop / Returns")).closest("tr")!;
    await within(row).findByRole("option", { name: "Ada" });
    fireEvent.change(within(row).getByRole("combobox"), { target: { value: "a1" } });
    expect(await within(row).findByRole("alert")).toHaveTextContent("channel is gone");
  });

  it("says why an agent keeps acting for a person", async () => {
    mockFetch({
      "/api/v1/teamsuser": { available: true, can_delegate: true, me: "h1", delegations: [{ agent_id: "a1", human_id: "h1", ms_user: "grace@example.org", since: "2026-01-01T00:00:00Z" }] },
      "/api/v1/agents": agents,
      "DELETE /api/v1/teamsuser/delegations/a1": refuse(500, "could not be revoked"),
    });
    renderWithProviders(<TeamsUserPanel me={testPrincipal()} />);
    fireEvent.click(await screen.findByRole("button", { name: "Trennen" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("could not be revoked");
  });
});
