import { beforeEach, describe, expect, it, vi } from "vitest";
import { act, fireEvent, screen, waitFor, within } from "@testing-library/react";
import WorkflowPage from "./WorkflowPage";
import { mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../../test/render";

beforeEach(() => {
  useGerman();
  vi.stubGlobal("ResizeObserver", class { observe() {} unobserve() {} disconnect() {} });
});

const now = () => new Date().toISOString();
const run = (id: string, no: string, extra = {}) => ({ id, case: no, title: `Case ${no}`, step: "b", state: "working", since: now(), log: [], ...extra });
const workflow = (extra = {}) => ({
  id: "w1", slug: "refunds", name: "Refunds", version: 3, mode: "steer", scope: "", owner: "ada", roles: { Desk: ["runa"] }, updated_at: now(), source: "",
  runs: { open: 0, working: 0, queued: 0, waiting: 0, stuck: 0 },
  steps: [
    { id: "t", kind: "trigger", next: { out: "b" } },
    { id: "b", kind: "agent", title: "Check", role: "Desk", next: { out: "f" } },
    { id: "f", kind: "approval", title: "Release", who: "ada", ask: "Pay {{b.amount}}?", options: ["yes", "no"], next: { yes: "e", no: "e" } },
    { id: "e", kind: "end" },
  ],
  ...extra,
});
const waiting = run("r2", "#2", { step: "f", state: "waiting", vars: { b: { amount: "40" } } });
const base = {
  "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
  "/api/v1/workflows/w1": workflow(),
  "/api/v1/workflows/w1/runs": [run("r1", "#1", { stuck: true }), waiting, run("r3", "#3", { state: "failed" })],
  "/api/v1/workflows/w1/runs/r2": waiting,
  "/api/v1/workflows/w1/runs/r1": run("r1", "#1"),
  "/api/v1/agents": [{ id: "a1", slug: "runa", display_name: "Runa", hired_at: now() }],
  "/api/v1/targets": [],
  "POST /api/v1/workflows/check": { problems: [] },
};
const show = (role = "org_admin", query = "") => renderWithProviders(<WorkflowPage me={testPrincipal(role)} />, { route: `/workflows/w1${query}`, path: "/workflows/:id" });
const tab = async (name: string) => fireEvent.click(await screen.findByRole("tab", { name: new RegExp(`^${name}`) }));

describe("A workflow", () => {
  it("keeps the change and says what is wrong when the server does not take it", async () => {
    const { sent } = mockFetch(base);
    const inner = globalThis.fetch;
    // Only watching is refused, by the check while editing and by the save;
    // 422 carries the problems, not only a sentence.
    vi.stubGlobal("fetch", async (url: string, init?: RequestInit) => {
      const res = await inner(url, init);
      const bad = String(init?.body ?? "").includes("mode: watch");
      const problems = bad ? [{ step: "b", code: "role", text: "nobody has the role" }] : [];
      if (String(url).endsWith("/check")) return Response.json({ problems });
      if (init?.method !== "PUT") return res;
      return bad ? Response.json({ error: "does not run", problems }, { status: 422 }) : Response.json({ version: 4 });
    });
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Nur beobachten" }));
    fireEvent.click(screen.getByRole("button", { name: "Ungespeichert · speichern" }));
    const blocked = await screen.findByRole("button", { name: "1 Problem" });
    expect(blocked).toBeDisabled();
    expect(blocked).toHaveAttribute("title", "nobody has the role");
    // The next change is checked again, and then it can be saved.
    fireEvent.click(screen.getByRole("button", { name: "Aus" }));
    const save = await screen.findByRole("button", { name: "Ungespeichert · speichern" });
    fireEvent.click(save);
    await waitFor(() => expect(screen.queryByRole("button", { name: /Ungespeichert/ })).toBeNull());
    const put = sent.filter((s) => s.method === "PUT");
    expect(put).toHaveLength(2);
    expect((put[0].body as { source: string }).source).toContain("mode: watch");
    expect((put[1].body as { source: string }).source).toContain("mode: off");
  });

  it("can only be deleted while it is off, and after the question", async () => {
    mockFetch(base);
    const { unmount } = show();
    await screen.findByText("Refunds");
    expect(screen.queryByRole("button", { name: "Löschen" })).toBeNull();
    unmount();
    const { sent } = mockFetch({ ...base, "/api/v1/workflows/w1": workflow({ mode: "off" }), "DELETE /api/v1/workflows/w1": refuse(409, "a run is open") });
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Löschen" }));
    const dialog = screen.getByRole("dialog", { name: "„Refunds“ löschen?" });
    expect(sent).toEqual([]);
    fireEvent.click(within(dialog).getByRole("button", { name: "Löschen" }));
    expect(await within(dialog).findByText("a run is open")).toBeInTheDocument();
  });

  it("puts what needs somebody first and opens it", async () => {
    mockFetch(base);
    show();
    await tab("Live");
    const panel = screen.getByRole("complementary", { name: "Details" });
    expect(await within(panel).findByText("Check · länger als erlaubt")).toBeInTheDocument();
    fireEvent.click(within(panel).getByText("Case #1"));
    expect(await within(panel).findByText("Vorgang #1")).toBeInTheDocument();
    fireEvent.click(within(panel).getByRole("button", { name: /Alle Vorgänge/ }));
    fireEvent.click(within(panel).getByRole("button", { name: /^Alle 2/ }));
    fireEvent.change(within(panel).getByPlaceholderText("Nach Nummer oder Titel suchen"), { target: { value: "#2" } });
    expect(within(panel).queryByText("Case #1")).toBeNull();
    expect(within(panel).getByText("Case #2")).toBeInTheDocument();
  });

  it("asks for a decision with the reported values and sends the option", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/workflows/w1/runs/r2/decide": waiting });
    show("org_admin", "?run=r2");
    expect(await screen.findByText("Pay 40?")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "yes" }));
    await waitFor(() => expect(sent).toEqual([{ method: "POST", path: "/workflows/w1/runs/r2/decide", body: { option: "yes" } }]));
  });

  it("says why a decision was not taken, and leaves it to be given again", async () => {
    mockFetch({ ...base, "POST /api/v1/workflows/w1/runs/r2/decide": refuse(409, "somebody else decided") });
    show("org_admin", "?run=r2");
    fireEvent.click(await screen.findByRole("button", { name: "yes" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("somebody else decided");
    expect(screen.getByRole("button", { name: "yes" })).toBeEnabled();
  });

  it("ends a run after the second step and shows why it could not", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/workflows/w1/runs/r2/cancel": refuse(409, "already over") });
    show("org_admin", "?run=r2");
    fireEvent.click(await screen.findByRole("button", { name: "Vorgang beenden" }));
    fireEvent.change(screen.getByPlaceholderText("Warum? (optional)"), { target: { value: " duplicate " } });
    fireEvent.click(screen.getByRole("button", { name: "Beenden" }));
    expect(await screen.findByText("already over")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ reason: "duplicate" });
  });

  it("starts a run by hand and opens it", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/workflows/w1/runs": run("r1", "#1") });
    show();
    await tab("Vorgänge");
    fireEvent.click(screen.getByRole("button", { name: "Vorgang von Hand starten" }));
    expect(screen.getByRole("button", { name: "Starten" })).toBeDisabled();
    fireEvent.change(screen.getByPlaceholderText(/Ticket oder Vorgang/), { target: { value: " #1 " } });
    fireEvent.change(screen.getByPlaceholderText("Titel (optional)"), { target: { value: "Case one" } });
    fireEvent.click(screen.getByRole("button", { name: "Starten" }));
    expect(await screen.findByText("Vorgang #1")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ case: "#1", vars: { title: "Case one" } });
  });

  it("saves the text as it was typed", async () => {
    const { sent } = mockFetch({ ...base, "PUT /api/v1/workflows/w1": { version: 4, warning: "role Desk has one member" } });
    show();
    await tab("Als Text");
    const save = screen.getByRole("button", { name: "Text speichern" });
    expect(save).toBeDisabled();
    await act(async () => {
      fireEvent.change(screen.getByRole("textbox"), { target: { value: "name: Other" } });
    });
    fireEvent.click(save);
    expect(await screen.findByText("role Desk has one member")).toBeInTheDocument();
    expect(sent.find((s) => s.method === "PUT")!.body).toEqual({ source: "name: Other" });
  });

  it("keeps a text that was begun over a change of tab, and asks when the workflow changed since", async () => {
    const ask = vi.fn(() => false);
    vi.stubGlobal("confirm", ask);
    mockFetch(base);
    show();
    await tab("Als Text");
    const text = () => screen.getByRole("textbox") as HTMLTextAreaElement;
    const was = text().value;
    fireEvent.change(text(), { target: { value: "name: Mine" } });
    await tab("Bearbeiten");
    await tab("Als Text");
    expect(text()).toHaveValue("name: Mine");
    expect(ask).not.toHaveBeenCalled();
    await tab("Bearbeiten");
    fireEvent.click(screen.getByRole("button", { name: "Nur beobachten" }));
    await tab("Als Text");
    expect(ask).toHaveBeenCalledOnce();
    expect(text()).toHaveValue("name: Mine");
    await tab("Bearbeiten");
    ask.mockReturnValue(true);
    await tab("Als Text");
    expect(text().value).toBe(was.replace("steer", "watch"));
  });

  it("is read and not changed by roles that may not manage", async () => {
    mockFetch({ ...base, "/api/v1/workflows/w1": workflow({ mode: "off" }) });
    show("auditor", "?run=r2");
    // The card names somebody else: it can be read, not answered.
    expect(await screen.findByRole("button", { name: "yes" })).toBeDisabled();
    expect(screen.queryByRole("button", { name: "Vorgang beenden" })).toBeNull();
    expect(screen.getByRole("button", { name: "Steuert" })).toBeDisabled();
    expect(screen.queryByRole("button", { name: "Löschen" })).toBeNull();
    await tab("Bearbeiten");
    expect(screen.queryByRole("toolbar", { name: "Bausteine" })).toBeNull();
    await tab("Als Text");
    expect(screen.getByRole("textbox")).toHaveAttribute("readonly");
    expect(screen.queryByRole("button", { name: "Text speichern" })).toBeNull();
  });

  it("says that the organisation has no such workflow", async () => {
    mockFetch({ "/api/v1/org/config-source": base["/api/v1/org/config-source"] });
    show();
    expect(await screen.findByText("Diesen Ablauf gibt es in deiner Organisation nicht.")).toBeInTheDocument();
  });
});
