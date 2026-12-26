import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import { Dreams, logDetail } from "./Dreams";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../../test/render";

beforeEach(() => useGerman());

const dream = (extra = {}) => ({
  id: "d1",
  agent_id: "a1",
  trigger: "nightly",
  status: "done",
  looked_at: 3,
  skipped: 0,
  started_at: "2026-01-02T03:00:00Z",
  finished_at: "2026-01-02T03:00:42Z",
  actions: [],
  ...extra,
});
const rename = { id: "x1", kind: "retitle", before: "Ticket 12", after: "Refunds", reason: "names a thing, not a case" };

describe("Dreams", () => {
  it("shows what was renamed and why, and takes one rename back", async () => {
    let actions: unknown[] = [rename, { id: "x2", kind: "merge", before: "", after: "" }];
    const { sent } = mockFetch({
      "/api/v1/agents/a1/dreams": () => [dream({ actions })],
      "POST /api/v1/dream-actions/x1/undo": () => {
        actions = [{ ...rename, undone_at: "2026-01-02T08:00:00Z" }];
        return { ok: true };
      },
    });
    const { container } = renderWithProviders(<Dreams agentId="a1" canManage />);
    expect(await screen.findByText("1 Titel umbenannt · 1 Dublette verschmolzen")).toBeInTheDocument();
    expect(screen.getByText("42 s")).toBeInTheDocument();
    expect(screen.queryByText("Ticket 12")).toBeNull();
    fireEvent.click(container.querySelector(".wiki-titles-h button")!);
    expect(screen.getByText("Ticket 12")).toBeInTheDocument();
    expect(screen.getByText("names a thing, not a case")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Rückgängig" }));
    expect(await screen.findByText("zurückgenommen")).toBeInTheDocument();
    expect(sent.map((s) => s.path)).toEqual(["/dream-actions/x1/undo"]);
  });

  it("offers to take a rename back only to somebody who may", async () => {
    mockFetch({ "/api/v1/agents/a1/dreams": [dream({ actions: [rename] })] });
    const { container } = renderWithProviders(<Dreams agentId="a1" canManage={false} />);
    await screen.findByText("1 Titel umbenannt");
    fireEvent.click(container.querySelector(".wiki-titles-h button")!);
    expect(screen.getByText("Ticket 12")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Rückgängig" })).toBeNull();
  });

  it("starts one and shows the clock of the running dream instead of the button", async () => {
    let list: unknown[] = [];
    mockFetch({
      "/api/v1/agents/a1/dreams": () => list,
      "POST /api/v1/agents/a1/dreams": () => {
        list = [dream({ status: "running", phase: "titles", finished_at: undefined, started_at: new Date().toISOString() })];
        return list[0];
      },
    });
    renderWithProviders(<Dreams agentId="a1" canManage />);
    expect(await screen.findByText("Dieser Agent hat noch nicht geträumt.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Träumen lassen" }));
    expect(await screen.findByText("Geht 3 Titel durch …")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Träumen lassen" })).toBeNull();
  });

  it("says why it could not start, and what a failed one ran into", async () => {
    mockFetch({
      "/api/v1/agents/a1/dreams": [dream({ status: "error", error: "no model available" })],
      "POST /api/v1/agents/a1/dreams": refuse(409, "agent is stopped"),
    });
    renderWithProviders(<Dreams agentId="a1" canManage />);
    expect(await screen.findByText("no model available")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Träumen lassen" }));
    expect(await screen.findByText("agent is stopped")).toBeInTheDocument();
  });

  it("offers no start to somebody who may only look", async () => {
    mockFetch({ "/api/v1/agents/a1/dreams": [dream()] });
    renderWithProviders(<Dreams agentId="a1" canManage={false} />);
    await waitFor(() => expect(screen.getByText("nichts zu tun")).toBeInTheDocument());
    expect(screen.queryByRole("button", { name: "Träumen lassen" })).toBeNull();
  });
});

describe("logDetail", () => {
  it("drops a summary that only repeats the page's name", () => {
    expect(logDetail("ergänzt: Refunds", "Refunds")).toBe("");
    expect(logDetail("neue Seite: Refunds", "")).toBe("Refunds");
  });
  it("keeps what it adds, also with a colon of its own", () => {
    expect(logDetail("Merged from: ticket 12", "Refunds")).toBe("Merged from: ticket 12");
  });
});
