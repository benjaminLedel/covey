import { beforeEach, expect, it } from "vitest";
import { screen, within } from "@testing-library/react";
import Ueberblick from "./Ueberblick";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const agent = (id: string, department_id?: string) => ({
  id,
  slug: id,
  display_name: id,
  department_id,
  hired_at: "2026-01-01T00:00:00Z",
  status: "sleeping",
  killed: false,
});

const show = (agents: unknown[]) => {
  mockFetch({
    "/api/v1/agents": agents,
    "/api/v1/departments": [
      { id: "d1", name: "Vertrieb" },
      { id: "d2", name: "Kundendienst" },
      { id: "d3", name: "Einkauf" },
    ],
    "/api/v1/inbox": { items: [], total: 0, pending: 0 },
    "/api/v1/org/running": [],
  });
  renderWithProviders(<Ueberblick me={{ ...testPrincipal(), TeamSurface: true }} />);
};

it("groups who rests by department, whoever has none last (#898)", async () => {
  show([agent("Ada", "d2"), agent("Runa"), agent("Bruno", "d1"), agent("Mira", "d2")]);
  const support = await screen.findByRole("group", { name: "Kundendienst" });
  expect(within(support).getAllByRole("link").map((a) => a.textContent)).toEqual(["Ada", "Mira"]);
  expect(screen.getAllByRole("group").map((g) => g.getAttribute("aria-label"))).toEqual([
    "Vertrieb",
    "Kundendienst",
    "Ohne Abteilung",
  ]);
});

it("stays one group while no department is in use", async () => {
  show([agent("Ada"), agent("Runa")]);
  expect(await screen.findByText("Runa")).toBeInTheDocument();
  expect(screen.queryByRole("group")).toBeNull();
});

it("marks who works on somebody's computer (#905)", async () => {
  show([agent("Ada"), { ...agent("Runa"), host: { id: "c1", name: "Studio", connected: false, mine: false } }]);
  const runa = (await screen.findByText("Runa")).closest("a")!;
  expect(within(runa).getByRole("img", { name: "Arbeitet auf dem Rechner „Studio“, der gerade nicht verbunden ist" })).toBeInTheDocument();
  expect(within(screen.getByText("Ada").closest("a")!).queryByRole("img", { name: /Rechner/ })).toBeNull();
});
