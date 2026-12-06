import { describe, expect, it } from "vitest";
import { screen } from "@testing-library/react";
import { AgentSecrets } from "./AgentSecrets";
import { mockFetch, renderWithProviders, useGerman } from "../../test/render";

/* A token covey created through automatic access provisioning (#791) says so
   beside the key: it is the one covey revokes when the agent goes, and a
   person who sees it knows not to look for it in their own notes. */
describe("AgentSecrets", () => {
  it("markiert einen von covey angelegten Token", async () => {
    useGerman();
    mockFetch({
      "/api/v1/agents/a1/secrets": [
        { key: "gitlab_token", prefix: "glpa", sensitive: true, agent_ids: [], values: [], provisioned: true },
        { key: "jira_token", prefix: "", sensitive: true, agent_ids: [], values: [] },
      ],
      "/api/v1/secrets": [],
    });
    renderWithProviders(<AgentSecrets agentId="a1" />);

    expect(await screen.findByText("gitlab_token")).toBeInTheDocument();
    expect(screen.getAllByText("von covey angelegt")).toHaveLength(1);
  });
});
