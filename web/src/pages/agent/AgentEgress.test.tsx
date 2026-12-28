import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, within } from "@testing-library/react";
import { AgentEgress } from "./AgentEgress";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../../test/render";

beforeEach(() => useGerman());

describe("What an agent may reach", () => {
  it("says why a template or a host stays as it is", async () => {
    const template = (id: string, name: string) => ({ id, name, description: "", hosts: [], agents: [] });
    mockFetch({
      "/api/v1/egress/templates": [template("t1", "Helpdesk"), template("t2", "Shop")],
      "/api/v1/egress/log?agent=a1": [],
      "/api/v1/egress": { enforced: true, open: false, defaults: [], env: [], runners: [] },
      "PUT /api/v1/agents/a1/egress/templates/t2": refuse(403, "not your agent"),
      "DELETE /api/v1/agents/a1/egress/hosts/h1": refuse(409, "still in use"),
      "/api/v1/agents/a1/egress": { template_ids: [], hosts: [{ id: "h1", pattern: "shop.example.org", note: "" }] },
    });
    renderWithProviders(<AgentEgress agentId="a1" canEdit />);
    const shop = (await screen.findByText("Shop")).closest("label")!;
    fireEvent.click(within(shop).getByRole("checkbox"));
    expect(await within(shop).findByRole("alert")).toHaveTextContent("not your agent");
    expect(screen.getAllByRole("alert")).toHaveLength(1);
    fireEvent.click(screen.getByRole("button", { name: /^shop\.example\.org/ }));
    expect(await screen.findByText("still in use")).toBeInTheDocument();
  });
});
