import { beforeEach, expect, it } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import Audit from "./Audit";
import { mockFetch, renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());

it("opens on the reports from the mail's link and marks one as done", async () => {
  const report = {
    id: "r1", message_id: "m1", author_kind: "agent", author_name: "Runa", text: "Something rude", reporter_name: "Ada",
    reason: "offensive", note: "Please look", status: "pending", created_at: "2026-03-02T10:00:00Z",
  };
  const { sent } = mockFetch({
    "/api/v1/audit?limit=300": [],
    "/api/v1/audit/conversations": { conversations: [], legacy: [] },
    "/api/v1/reports": [report],
    "POST /api/v1/reports/r1/resolve": {},
  });
  renderWithProviders(<Audit />, { route: "/audit?view=reports" });
  expect(await screen.findByText("Something rude")).toBeInTheDocument();
  expect(screen.getByText("Beleidigend oder verletzend")).toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Meldungen (1)" })).toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Erledigt" }));
  await waitFor(() => expect(sent.map((s) => s.path)).toContain("/reports/r1/resolve"));
});
