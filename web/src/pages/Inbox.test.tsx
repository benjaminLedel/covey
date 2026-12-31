import { describe, it, expect, beforeEach, vi } from "vitest";
import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import Inbox, { waitingSince } from "./Inbox";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";
import type { ImprovementItem, InboxEntry } from "../api";

/* The inbox carries two kinds that must not feel the same: at an approval an
   agent waits, at an open point nobody waits. What the tests pin down is
   exactly that — the order on top, the separation below and the role boundary
   that hangs on the files of a proposal. */

const vorschlag: ImprovementItem = {
  id: "11111111-0000-0000-0000-000000000001",
  agent_id: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
  kind: "proposal",
  title: "Teilergebnis vor dem Turn-Limit abschließen",
  rationale: "22 von 23 Läufen endeten am Turn-Limit.",
  base_version: 7,
  files: { "PLAYBOOKS.md": "## Turn-Limit\nSchließe ab." },
  status: "pending",
  decision_note: "",
  applied_version: 0,
  created_at: "2026-01-02T10:00:00Z",
  agent_slug: "qa",
  agent_name: "QA-Agent",
  current_version: 7,
  stale: false,
  needs_security: false,
  diff: [{ file: "PLAYBOOKS.md", before: "## Vorgehen\nAlt.", after: "## Turn-Limit\nSchließe ab." }],
};

const eintragVorschlag = (over: Partial<ImprovementItem> = {}): InboxEntry => ({
  type: "proposal",
  id: vorschlag.id,
  agent_id: vorschlag.agent_id,
  agent_slug: "qa",
  agent_name: "QA-Agent",
  title: vorschlag.title,
  status: over.status ?? "pending",
  pending: (over.status ?? "pending") === "pending",
  created_at: vorschlag.created_at,
  item: { ...vorschlag, ...over },
});

const eintragFreigabe = (): InboxEntry => ({
  type: "approval",
  id: "22222222-0000-0000-0000-000000000002",
  agent_id: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
  agent_slug: "qa",
  agent_name: "QA-Agent",
  title: "zammad:reply_external",
  status: "pending",
  pending: true,
  created_at: "2026-01-01T09:00:00Z",
  approval: {
    id: "22222222-0000-0000-0000-000000000002",
    agent_id: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
    action: "zammad:reply_external",
    params: { ticket: 4711 },
    status: "pending",
    requested_at: "2026-01-01T09:00:00Z",
  },
});

const eintragFrage = (): InboxEntry => ({
  type: "question",
  id: "33333333-0000-0000-0000-000000000003",
  task_id: "33333333-0000-0000-0000-000000000003",
  agent_id: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
  agent_slug: "qa",
  agent_name: "QA-Agent",
  title: "Globex-Rechnung prüfen",
  status: "pending",
  pending: true,
  created_at: "2026-01-01T08:00:00Z",
  question: {
    task_id: "33333333-0000-0000-0000-000000000003",
    task_title: "Globex-Rechnung prüfen",
    text: "Darf ich Globex 5000 EUR erstatten?",
    asked_at: "2026-01-01T08:00:00Z",
  },
});

// The server serves one page per query. The test answers by the `type`
// parameter, so the groups below show the same as in real usage.
const seiten = (items: InboxEntry[]) => {
  const von = (typ?: string) => {
    const gefiltert = typ ? items.filter((i) => i.type === typ) : items;
    return { items: gefiltert, total: gefiltert.length, pending: gefiltert.filter((i) => i.pending).length };
  };
  return {
    "/api/v1/agents": [],
    "/api/v1/inbox?type=question": von("question"),
    "/api/v1/inbox?type=approval": von("approval"),
    "/api/v1/inbox?type=proposal": von("proposal"),
    "/api/v1/inbox?type=finding": von("finding"),
    "/api/v1/inbox?type=issue": von("issue"),
    "/api/v1/inbox": von(),
  };
};

describe("Posteingang", () => {
  beforeEach(() => useGerman());

  it("shows a purchase with amount, shop and purpose, and offers no text to edit (#983)", async () => {
    const e = eintragFreigabe();
    e.title = "browser:pay";
    e.approval = {
      ...e.approval!,
      action: "browser:pay",
      params: { site: "shop.example.org", amount: "23.90", currency: "EUR", purpose: "wort ".repeat(30).trim() },
    };
    mockFetch(seiten([e]));
    renderWithProviders(<Inbox me={testPrincipal()} />);
    expect((await screen.findAllByText(/23,90\s€ bei shop\.example\.org/)).length).toBeGreaterThan(0);
    expect(screen.queryByText("browser:pay")).not.toBeInTheDocument();
    expect(screen.queryByRole("textbox")).not.toBeInTheDocument();
  });

  it("stellt oben, was zu entscheiden ist — die Freigabe zuerst", async () => {
    // The order comes from the server (sort=urgent); the test records that
    // the page does not sort it again.
    mockFetch(seiten([eintragFreigabe(), eintragVorschlag()]));
    renderWithProviders(<Inbox me={testPrincipal()} />);

    // The header is static — what gets awaited are the cards, not it.
    await waitFor(() => expect(document.querySelectorAll(".card").length).toBe(2));
    const karten = document.querySelectorAll(".card");
    expect(within(karten[0] as HTMLElement).getByText("Freigabe")).toBeInTheDocument();
    expect(within(karten[1] as HTMLElement).getByText("Vorschlag")).toBeInTheDocument();
  });

  it("sagt bei einer Freigabe, dass ein Agent wartet — beim Vorschlag nicht", async () => {
    mockFetch(seiten([eintragFreigabe()]));
    renderWithProviders(<Inbox me={testPrincipal()} />);
    expect(await screen.findByText(/Aufgabe steht still/)).toBeInTheDocument();
    expect(await screen.findByRole("button", { name: "Freigeben" })).toBeEnabled();
  });

  it("gruppiert die Auflistung nach Sorte", async () => {
    mockFetch(seiten([eintragFreigabe(), eintragVorschlag()]));
    renderWithProviders(<Inbox me={testPrincipal()} />);

    await screen.findByText("Alle Vorgänge");
    // One heading per kind with the count from the server's total.
    expect(await screen.findByRole("heading", { name: /Freigabe \(1\)/ })).toBeInTheDocument();
    expect(await screen.findByRole("heading", { name: /Vorschlag \(1\)/ })).toBeInTheDocument();
    // And no empty group.
    expect(screen.queryByRole("heading", { name: /Befund/ })).not.toBeInTheDocument();
  });

  it("lässt den Teamleiter einen Vorschlag auf ACCESS.md nicht annehmen", async () => {
    mockFetch(seiten([eintragVorschlag({ needs_security: true })]));
    renderWithProviders(<Inbox me={testPrincipal("agent_owner")} />);

    expect(await screen.findByText(/Security entscheidet/)).toBeInTheDocument();
    expect(screen.getAllByRole("button", { name: "Annehmen" })[0]).toBeDisabled();
    // Rejecting takes nothing away and stays available.
    expect(screen.getAllByRole("button", { name: "Ablehnen" })[0]).toBeEnabled();
  });

  it("sperrt die Annahme, solange dieselbe Datei fremd geändert wurde", async () => {
    mockFetch(seiten([eintragVorschlag({ stale: true, current_version: 9, conflicts: ["PLAYBOOKS.md"] })]));
    renderWithProviders(<Inbox me={testPrincipal()} />);

    expect(await screen.findByText(/Konflikt: PLAYBOOKS.md/)).toBeInTheDocument();
    expect(screen.getAllByRole("button", { name: "Annehmen" })[0]).toBeDisabled();
  });

  it("zeigt den Diff erst auf Klick", async () => {
    mockFetch(seiten([eintragVorschlag()]));
    renderWithProviders(<Inbox me={testPrincipal()} />);

    const toggle = (await screen.findAllByRole("button", { name: /Änderung ansehen/ }))[0];
    expect(screen.queryByText(/− ## Vorgehen/)).not.toBeInTheDocument();
    await userEvent.click(toggle);
    expect(screen.getByText(/− ## Vorgehen/)).toBeInTheDocument();
  });

  it("schickt die Entscheidung mit der Notiz an den Server", async () => {
    const { calls } = mockFetch({
      ...seiten([eintragVorschlag()]),
      [`POST /api/v1/improvements/${vorschlag.id}/decide`]: vorschlag,
    });
    renderWithProviders(<Inbox me={testPrincipal()} />);

    await userEvent.type((await screen.findAllByPlaceholderText(/Notiz/))[0], "Gute Beobachtung.");
    await userEvent.click(screen.getAllByRole("button", { name: "Annehmen" })[0]);
    await waitFor(() => expect(calls.some((c) => c.startsWith("POST") && c.includes("/decide"))).toBe(true));
  });

  it("zeigt die Rückfrage eines Agenten ganz und führt in sein Gespräch", async () => {
    mockFetch(seiten([eintragFrage(), eintragFreigabe()]));
    renderWithProviders(<Inbox me={testPrincipal("controlling")} />);

    await waitFor(() => expect(document.querySelectorAll(".card").length).toBe(2));
    const karte = document.querySelectorAll(".card")[0] as HTMLElement;
    expect(within(karte).getByText("Rückfrage")).toBeInTheDocument();
    expect(within(karte).getByText("Darf ich Globex 5000 EUR erstatten?")).toBeInTheDocument();
    expect(within(karte).getByRole("link", { name: "Im Gespräch antworten" })).toHaveAttribute(
      "href",
      "/team/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
    );
    // The server lists only questions this seat may answer — whatever its role.
    expect(await screen.findByRole("heading", { name: /Rückfrage \(1\)/ })).toBeInTheDocument();
  });

  it("verwirft eine Rückfrage nach der Bestätigung und nicht ohne sie", async () => {
    const id = eintragFrage().question!.task_id;
    const { calls } = mockFetch({ ...seiten([eintragFrage()]), [`POST /api/v1/tasks/${id}/cancel`]: {} });
    const confirm = vi.spyOn(window, "confirm").mockReturnValue(false);
    renderWithProviders(<Inbox me={testPrincipal()} />);

    const knopf = await screen.findByRole("button", { name: "Verwerfen" });
    await userEvent.click(knopf);
    expect(confirm.mock.calls[0][0]).toContain("Die Aufgabe endet ohne Antwort");
    expect(calls.some((c) => c.startsWith("POST"))).toBe(false);

    confirm.mockReturnValue(true);
    await userEvent.click(knopf);
    await waitFor(() => expect(calls.some((c) => c.startsWith("POST") && c.endsWith(`/tasks/${id}/cancel`))).toBe(true));
    confirm.mockRestore();
  });

  it("hält Controlling von den Arbeitsakten fern und zeigt ihm die Freigaben", async () => {
    mockFetch(seiten([eintragFreigabe()]));
    renderWithProviders(<Inbox me={testPrincipal("controlling")} />);

    expect(await screen.findByRole("heading", { name: /Freigabe \(1\)/ })).toBeInTheDocument();
    // The kinds of the work record are not queried at all.
    expect(screen.queryByRole("heading", { name: /Vorschlag/ })).not.toBeInTheDocument();
  });
});

it("an open entry says how long it has waited, a decided one does not", () => {
  const now = Date.parse("2026-03-20T12:00:00Z");
  const at = (iso: string, pending = true) => waitingSince({ pending, created_at: iso }, "en", now);
  expect(at("2026-03-20T08:00:00Z")).toBe("");
  expect(at("2026-03-08T08:00:00Z")).toBe("12 days ago");
  expect(at("2026-03-08T08:00:00Z", false)).toBe("");
});
