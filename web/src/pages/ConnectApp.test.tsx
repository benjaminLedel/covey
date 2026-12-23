import { beforeEach, expect, it } from "vitest";
import { screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import ConnectApp from "./ConnectApp";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

it("names the organisations, and makes a code only on the click (#897)", async () => {
  const { calls } = mockFetch({
    "/api/v1/auth/memberships": [
      { org_id: "a", org_name: "Acme", role: "org_admin" },
      { org_id: "b", org_name: "Globex", role: "auditor" },
    ],
    "POST /api/v1/auth/pairings": { id: "p", code: "coveypair_x", expires_at: "2026-01-01T00:00:00Z" },
  });
  renderWithProviders(<ConnectApp me={testPrincipal()} />, { route: "/profile/app?state=abc" });
  expect(await screen.findByText("Globex")).toBeInTheDocument();
  expect(calls.some((c) => c.startsWith("POST"))).toBe(false);
  await userEvent.click(screen.getByRole("button", { name: "Verbinden" }));
  const link = await screen.findByRole("link", { name: "App noch einmal öffnen" });
  expect(link.getAttribute("href")).toMatch(/^covey:\/\/pair\?.*code=coveypair_x&state=abc$/);
});
