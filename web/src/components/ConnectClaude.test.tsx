import { beforeEach, expect, it } from "vitest";
import { fireEvent, screen } from "@testing-library/react";
import ConnectClaude from "./ConnectClaude";
import { mockFetch, renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());

it("turns one click into the line to paste", async () => {
  const { sent } = mockFetch({ "POST /api/v1/auth/api-keys": { id: "k1", token: "covey_abc" } });
  renderWithProviders(<ConnectClaude />);
  fireEvent.click(screen.getByRole("button", { name: "Mit Claude Code verbinden" }));

  const line = await screen.findByText(/^claude mcp add/);
  expect(line).toHaveTextContent(`${window.location.origin}/api/v1/mcp --header "Authorization: Bearer covey_abc"`);
  expect(sent).toEqual([{ method: "POST", path: "/auth/api-keys", body: { name: "Claude Code", scope: "handover" } }]);

  // Shown once: put away, it is gone.
  fireEvent.click(screen.getByRole("button", { name: "Verstanden" }));
  expect(screen.queryByText(/^claude mcp add/)).toBeNull();
});
