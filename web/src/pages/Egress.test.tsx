import { describe, it, expect, beforeEach } from "vitest";
import { screen } from "@testing-library/react";
import Egress from "./Egress";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";

describe("Egress-Status pro Runner (#448)", () => {
  beforeEach(() => useGerman());

  it("nennt Runner, auf denen nichts erzwungen wird, statt nur „erzwungen“ zu sagen", async () => {
    mockFetch({
      "/api/v1/egress/stats": { allowed_24h: 0, blocked_24h: 0, top_blocked: [] },
      "/api/v1/egress/templates": [],
      "/api/v1/egress/builtins": [],
      "/api/v1/egress": {
        enforced: true,
        open: false,
        defaults: [],
        env: [],
        runners: [
          { id: "r1", name: "Build host", egress: "off", enforced: false },
          { id: "r2", name: "GPU", egress: "", enforced: false },
          { id: "r3", name: "Sicher", egress: "network", enforced: true },
        ],
      },
    });
    renderWithProviders(<Egress me={testPrincipal("org_admin")} />, { route: "/egress", path: "/egress/*" });
    const status = await screen.findByTestId("egress-status");
    expect(status).toHaveTextContent("Auf dem Runner „Build host“ wird nichts erzwungen");
    expect(status).toHaveTextContent("Der Runner „GPU“ sagt nicht, ob er erzwingt");
    expect(status).not.toHaveTextContent("Sicher");
  });
});
