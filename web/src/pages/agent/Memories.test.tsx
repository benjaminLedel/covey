import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { Memories } from "./Memories";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../../test/render";

beforeEach(() => useGerman());

const page = (slug: string, title: string, extra = {}) => ({
  id: `id-${slug}`,
  slug,
  title,
  content: "",
  links: [],
  source: "agent",
  type: "kunde",
  created_at: "2026-01-01T10:00:00Z",
  updated_at: "2026-01-01T10:00:00Z",
  ...extra,
});
const ada = page("ada", "Ada", { content: "# Ada\nPays late. See [[billing]] and [[gone]].", links: ["billing", "gone"], updated_at: "2026-01-03T10:00:00Z" });
const billing = page("billing", "Billing", { type: "system", content: "The **shop** system." });
const zoe = page("zoe", "Zoe", { updated_at: "2026-01-02T10:00:00Z" });
const clean = { pages: 3, links: 1, orphans: 0, dead_links: 0, untyped: 0, episodic: 0, duplicate: 0, stubs: 0, findings: [] };

const base = {
  "/api/v1/agents/a1/memories": [ada, billing, zoe],
  "/api/v1/agents/a1/wiki/health": clean,
};
const show = (canManage = true, route = "/agents/a1") =>
  renderWithProviders(<Memories agentId="a1" canManage={canManage} />, { route });

describe("An agent's memory", () => {
  it("opens a page, follows its links and shows which pages point back, with the sentence", async () => {
    mockFetch(base);
    const { container } = show();
    fireEvent.click(await screen.findByText("Billing"));
    const context = container.querySelector(".wiki-quote")!;
    expect(context).toHaveTextContent("See [[billing]] and [[gone]]");
    fireEvent.click(within(context.closest(".wiki-ctx") as HTMLElement).getByRole("button", { name: "Ada" }));
    const body = container.querySelector(".wiki-body") as HTMLElement;
    expect(body).toHaveTextContent("Pays late.");
    // A link to a page that does not exist leads nowhere and says so.
    const dead = within(body).getByRole("button", { name: "gone" });
    expect(dead).toHaveAttribute("title", "Seite existiert noch nicht");
    fireEvent.click(dead);
    expect(container.querySelector(".wiki-body")).toHaveTextContent("Pays late.");
    fireEvent.click(within(body).getByRole("button", { name: "billing" }));
    expect(container.querySelector(".wiki-body")).toHaveTextContent("The shop system.");
  });

  it("saves an edited page and keeps the text when the server refuses", async () => {
    let refused = true;
    const { sent } = mockFetch({
      ...base,
      "PATCH /api/v1/memories/id-billing": () => (refused ? refuse(409, "changed meanwhile") : {}),
    });
    show(true, "/agents/a1?page=billing");
    fireEvent.click(await screen.findByRole("button", { name: "Ändern" }));
    fireEvent.change(screen.getByDisplayValue("The **shop** system."), { target: { value: "The new shop." } });
    fireEvent.click(screen.getByRole("button", { name: "Speichern" }));
    expect(await screen.findByText("changed meanwhile")).toBeInTheDocument();
    expect(screen.getByDisplayValue("The new shop.")).toBeInTheDocument();
    refused = false;
    fireEvent.click(screen.getByRole("button", { name: "Speichern" }));
    await waitFor(() => expect(screen.queryByDisplayValue("The new shop.")).toBeNull());
    expect(sent.at(-1)?.body).toEqual({ content: "The new shop.", title: "Billing" });
  });

  it("forgets a page and closes it", async () => {
    let pages = [ada, billing, zoe];
    const { sent } = mockFetch({
      ...base,
      "/api/v1/agents/a1/memories": () => pages,
      "DELETE /api/v1/memories/id-zoe": () => {
        pages = [ada, billing];
        return {};
      },
    });
    show(true, "/agents/a1?page=zoe");
    fireEvent.click(await screen.findByRole("button", { name: "Vergessen" }));
    const ask = screen.getByRole("dialog", { name: "„Zoe“ vergessen?" });
    expect(sent).toEqual([]);
    fireEvent.click(within(ask).getByRole("button", { name: "Vergessen" }));
    await waitFor(() => expect(screen.queryByText("Zoe")).toBeNull());
    expect(sent).toEqual([{ method: "DELETE", path: "/memories/id-zoe", body: undefined }]);
    expect(screen.getByText("Öffnen zum Lesen")).toBeInTheDocument();
  });

  it("keeps the page and the question when it could not be forgotten", async () => {
    mockFetch({ ...base, "/api/v1/agents/a1/memories": [ada, zoe], "DELETE /api/v1/memories/id-zoe": refuse(500, "memory is locked") });
    show(true, "/agents/a1?page=zoe");
    fireEvent.click(await screen.findByRole("button", { name: "Vergessen" }));
    const ask = screen.getByRole("dialog");
    fireEvent.click(within(ask).getByRole("button", { name: "Vergessen" }));
    expect(await within(ask).findByRole("alert")).toHaveTextContent("memory is locked");
    expect(screen.queryByText("Öffnen zum Lesen")).toBeNull();
  });

  it("remembers something new with its kind", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/agents/a1/memories": {} });
    show();
    const text = await screen.findByPlaceholderText(/^Wissen mitgeben/);
    const remember = screen.getByRole("button", { name: "Merken" });
    expect(remember).toBeDisabled();
    fireEvent.change(text, { target: { value: "Grace prefers mail." } });
    fireEvent.change(screen.getByPlaceholderText(/^Titel \(optional\)/), { target: { value: "Grace" } });
    fireEvent.change(screen.getByDisplayValue("ohne Typ"), { target: { value: "person" } });
    fireEvent.click(remember);
    await waitFor(() => expect(text).toHaveValue(""));
    expect(sent).toEqual([
      { method: "POST", path: "/agents/a1/memories", body: { content: "Grace prefers mail.", title: "Grace", type: "person" } },
    ]);
  });

  it("lets somebody who may only look read, but neither add nor change", async () => {
    mockFetch(base);
    show(false);
    fireEvent.click(await screen.findByText("Billing"));
    expect(screen.queryByRole("button", { name: "Ändern" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Vergessen" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Merken" })).toBeNull();
  });

  it("searches on the server and says when nothing fits", async () => {
    const { calls } = mockFetch({ "/api/v1/agents/a1/memories?q=late%20payer": [{ ...ada, score: 0.87 }], "/api/v1/agents/a1/memories?q=nothing": [], ...base });
    const { container } = show();
    const box = await screen.findByPlaceholderText("Wiki durchsuchen …");
    fireEvent.change(box, { target: { value: "late payer " } });
    expect(await screen.findByText("87%")).toBeInTheDocument();
    expect(container.querySelectorAll(".wiki-node")).toHaveLength(1);
    fireEvent.change(box, { target: { value: "nothing" } });
    expect(await screen.findByText("Keine Treffer.")).toBeInTheDocument();
    expect(calls).toContain("GET /api/v1/agents/a1/memories?q=late%20payer");
  });

  it("narrows the pages to a finding and lifts it again", async () => {
    mockFetch({
      ...base,
      "/api/v1/agents/a1/wiki/health": { ...clean, orphans: 1, findings: [{ kind: "orphan", slug: "zoe" }] },
    });
    const { container } = show();
    const labels = () => [...container.querySelectorAll(".wiki-node .lbl")].map((n) => n.textContent);
    fireEvent.click(await screen.findByRole("button", { name: "1 verwaist" }));
    expect(labels()).toEqual(["Zoe"]);
    fireEvent.click(screen.getByRole("button", { name: "Filter aufheben" }));
    expect(labels()).toEqual(["Ada", "Zoe", "Billing"]);
  });

  it("sorts by what is linked most and keeps the choice", async () => {
    mockFetch({
      ...base,
      "/api/v1/agents/a1/memories": [page("a", "Aa", { links: ["m"] }), page("b", "Bb", { links: ["m"], updated_at: "2026-02-01T00:00:00Z" }), page("m", "Mm")],
    });
    const first = show();
    const labels = (c: HTMLElement) => [...c.querySelectorAll(".wiki-node .lbl")].map((n) => n.textContent);
    const sort = await screen.findByLabelText("Sortierung");
    expect(labels(first.container)).toEqual(["Bb", "Aa", "Mm"]);
    fireEvent.change(sort, { target: { value: "relevance" } });
    expect(labels(first.container)).toEqual(["Mm", "Bb", "Aa"]);
    fireEvent.change(sort, { target: { value: "title" } });
    expect(labels(first.container)).toEqual(["Aa", "Bb", "Mm"]);
    first.unmount();
    show();
    expect(await screen.findByLabelText("Sortierung")).toHaveValue("title");
  });

  it("groups the log by day and leads from an entry to its page", async () => {
    const at = (days: number) => new Date(Date.now() - days * 86_400_000).toISOString();
    mockFetch({
      ...base,
      "/api/v1/agents/a1/wiki/log": [
        { id: 3, op: "write", page_slug: "ada", summary: "bearbeitet: Ada", created_at: at(0) },
        { id: 2, op: "delete", page_slug: "old-page", summary: "gelöscht: An old page", created_at: at(1) },
        { id: 1, op: "ingest", page_slug: "zoe", summary: "Added from a ticket", created_at: "2025-03-04T12:00:00Z" },
      ],
    });
    const { container } = show();
    fireEvent.click(await screen.findByRole("button", { name: "Verlauf" }));
    await screen.findByText("Heute");
    const days = [...container.querySelectorAll(".wiki-log-day")] as HTMLElement[];
    expect(days.map((d) => d.querySelector(".wiki-log-day-h")?.textContent)).toEqual(["Heute", "Gestern", "04. März 2025"]);
    // A page that is gone keeps the sentence of the log instead of its slug.
    expect(days[1]).toHaveTextContent("gelöschtAn old page");
    expect(within(days[1]).queryByRole("button")).toBeNull();
    expect(days[2]).toHaveTextContent("Zoe · Added from a ticket");
    fireEvent.click(within(days[0]).getByRole("button", { name: "Ada" }));
    expect(await screen.findByText(/Pays late/)).toBeInTheDocument();
  });

  it("says that nothing was learned yet", async () => {
    mockFetch({ ...base, "/api/v1/agents/a1/memories": null });
    show();
    expect(await screen.findByText("Noch nichts gelernt.")).toBeInTheDocument();
  });
});
