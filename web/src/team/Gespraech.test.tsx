import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Gespraech from "./Gespraech";
import { mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const me = testPrincipal();
const at = "2026-03-02T10:00:00Z";
const member = (kind: string, id: string, name: string, extra = {}) => ({ kind, id, name, role: "member", joined_at: at, muted: false, ...extra });
const mine = member("human", me.ID, "Test Admin", { role: "owner" });
const ada = member("human", "h1", "Ada", { email: "ada@example.org" });
const bot = member("agent", "a1", "Runa", { slug: "runa" });
const group = { id: "c1", org_id: "o1", kind: "group", title: "Launch", created_at: at, last_message_at: at, members: [mine, ada, bot] };
const said = (id: string, text: string, extra = {}) => ({
  id, conversation_id: "c1", author_kind: "human", author_id: "h1", author_name: "Ada", text, kind: "text", created_at: at, ...extra,
});
const base = {
  "/api/v1/conversations/c1": group,
  "/api/v1/conversations/c1/messages": { messages: [said("m1", "Hello"), said("m2", "On it", { author_kind: "agent", author_id: "a1", author_name: "Runa" })], more: false, pending: false },
  "POST /api/v1/conversations/c1/read": {},
  "/api/v1/org/chat-triage": { mode: "auto", available: true },
  "/api/v1/org/chart": {
    humans: [{ id: me.ID, display_name: "Test Admin" }, { id: "h1", display_name: "Ada" }, { id: "h2", display_name: "Grace" }],
    agents: [{ id: "a1", display_name: "Runa", hired_at: at }, { id: "a2", display_name: "Silas", hired_at: at }, { id: "a3", display_name: "Candidate" }],
    departments: [],
  },
};
const show = (who = me) => renderWithProviders(<Gespraech id="c1" me={who} />, { route: "/team/c/c1" });
const write = (text: string) => {
  const field = screen.getByRole("textbox", { name: "Nachricht schreiben" });
  fireEvent.change(field, { target: { value: text } });
  return field;
};
const changes = (sent: { method: string; path: string; body: unknown }[]) => sent.filter((s) => !s.path.endsWith("/read"));

describe("A conversation with members", () => {
  it("keeps what was written when it could not be sent, and clears it when it was", async () => {
    let down = true;
    const { sent } = mockFetch({ ...base, "POST /api/v1/conversations/c1/messages": () => (down ? refuse(503, "try again later") : {}) });
    show();
    await screen.findByText("Hello");
    const field = write("  Are we ready? ");
    fireEvent.keyDown(field, { key: "Enter", shiftKey: true });
    expect(changes(sent)).toEqual([]);
    fireEvent.keyDown(field, { key: "Enter" });
    expect(await screen.findByText("try again later")).toBeInTheDocument();
    expect(field).toHaveValue("  Are we ready? ");
    down = false;
    fireEvent.click(screen.getByRole("button", { name: "Senden" }));
    await waitFor(() => expect(field).toHaveValue(""));
    expect(changes(sent)[1].body).toEqual({ text: "Are we ready?" });
  });

  it("answers a colleague by reference, which can be taken back", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/conversations/c1/messages": {} });
    show();
    const reply = await screen.findByRole("button", { name: "Antworten" });
    fireEvent.click(reply);
    expect(screen.getByText("Antwort an Runa")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Abbrechen" }));
    expect(screen.queryByText("Antwort an Runa")).toBeNull();
    fireEvent.click(reply);
    write("Thanks");
    fireEvent.click(screen.getByRole("button", { name: "Senden" }));
    await waitFor(() => expect(changes(sent)).toHaveLength(1));
    expect(changes(sent)[0].body).toEqual({ text: "Thanks", reply_to: "m2" });
  });

  it("puts in the handle an agent is woken by, without sending the message", async () => {
    const { sent } = mockFetch(base);
    show();
    await screen.findByText("Hello");
    const field = write("@");
    const options = within(await screen.findByRole("listbox")).getAllByRole("option");
    expect(options.map((o) => o.textContent)).toEqual([expect.stringContaining("@runa"), expect.stringContaining("@Ada")]);
    fireEvent.keyDown(field, { key: "ArrowDown" });
    fireEvent.keyDown(field, { key: "ArrowUp" });
    fireEvent.keyDown(field, { key: "Enter" });
    expect(field).toHaveValue("@runa ");
    expect(changes(sent)).toEqual([]);
  });

  it("asks for the page before the oldest message and puts it above", async () => {
    const { calls } = mockFetch({
      "/api/v1/conversations/c1/messages?before=": { messages: [said("m0", "The very first")], more: false, pending: false },
      ...base,
      "/api/v1/conversations/c1/messages": { messages: [said("m1", "Hello")], more: true, pending: false },
    });
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Ältere Nachrichten zeigen" }));
    const first = await screen.findByText("The very first");
    expect(first.compareDocumentPosition(screen.getByText("Hello")) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(calls).toContain(`GET /api/v1/conversations/c1/messages?before=${encodeURIComponent(at)}&before_id=m1`);
    expect(screen.queryByRole("button", { name: "Ältere Nachrichten zeigen" })).toBeNull();
  });

  it("marks as read up to the newest message", async () => {
    const { sent } = mockFetch(base);
    show();
    await waitFor(() => expect(sent).toEqual([{ method: "POST", path: "/conversations/c1/read", body: { at } }]));
  });

  it("lets the owner rename, take in and take out", async () => {
    const { sent } = mockFetch({
      ...base,
      "PATCH /api/v1/conversations/c1": group,
      "POST /api/v1/conversations/c1/members": refuse(403, "out of reach"),
      "DELETE /api/v1/conversations/c1/members/human/h1": {},
    });
    show();
    await screen.findByText("Hello");
    fireEvent.click(screen.getByRole("button", { name: "Mehr" }));
    fireEvent.click(await screen.findByRole("menuitem", { name: "Gruppe umbenennen" }));
    const title = screen.getByRole("textbox", { name: "Gruppenname" });
    expect(title).toHaveValue("Launch");
    fireEvent.change(title, { target: { value: "Relaunch" } });
    fireEvent.submit(title);
    await waitFor(() => expect(changes(sent)[0]).toEqual({ method: "PATCH", path: "/conversations/c1", body: { title: "Relaunch" } }));

    fireEvent.click(screen.getAllByRole("button", { name: "Mitglieder" })[0]);
    const panel = screen.getByRole("region", { name: "Mitglieder" });
    // Only who is not in it yet, and no agent that was never hired.
    expect(within(panel).getAllByRole("option").map((o) => o.textContent)).toEqual(["Mitglied hinzufügen", "Grace", "Silas"]);
    // Everybody but oneself can be taken out.
    expect(within(panel).getAllByRole("button", { name: "Entfernen" })).toHaveLength(2);
    fireEvent.change(within(panel).getByRole("combobox"), { target: { value: "agent:a2" } });
    fireEvent.click(within(panel).getByRole("button", { name: "Hinzufügen" }));
    expect(await within(panel).findByText(/out of reach/)).toBeInTheDocument();
    fireEvent.click(within(panel).getAllByRole("button", { name: "Entfernen" })[0]);
    await waitFor(() => expect(changes(sent).slice(1)).toEqual([
      { method: "POST", path: "/conversations/c1/members", body: { kind: "agent", id: "a2" } },
      expect.objectContaining({ method: "DELETE", path: "/conversations/c1/members/human/h1" }),
    ]));
  });

  it("offers a plain member neither renaming nor removing", async () => {
    mockFetch({ ...base, "/api/v1/conversations/c1": { ...group, members: [{ ...mine, role: "member" }, { ...ada, role: "owner" }, bot] } });
    show();
    await screen.findByText("Hello");
    fireEvent.click(screen.getAllByRole("button", { name: "Mitglieder" })[0]);
    expect(screen.queryByRole("button", { name: "Entfernen" })).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Mehr" }));
    expect(await screen.findByRole("menuitem", { name: "Gruppe verlassen" })).toBeInTheDocument();
    expect(screen.queryByRole("menuitem", { name: "Gruppe umbenennen" })).toBeNull();
  });

  it("says why an answer takes long, and sends only who can change it there", async () => {
    mockFetch({ ...base, "/api/v1/org/chat-triage": { mode: "auto", available: false } });
    const { unmount } = show();
    expect(await screen.findByRole("link", { name: "Zugangsdaten" })).toHaveAttribute("href", "/secrets");
    unmount();
    show(testPrincipal("agent_owner"));
    expect(await screen.findByText(/Eine Administratorin kann sie/)).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Zugangsdaten" })).toBeNull();
  });

  it("reports a message with a reason, and blocks its author in the same step", async () => {
    const { sent } = mockFetch({
      ...base,
      "/api/v1/blocks": { blocked: [] },
      "POST /api/v1/conversations/c1/messages/m1/report": { id: "r1" },
    });
    show();
    await screen.findByText("Hello");
    fireEvent.click(screen.getAllByRole("button", { name: "Melden" })[0]);
    const dialog = within(screen.getByRole("dialog"));
    expect(dialog.getByRole("button", { name: "Melden" })).toBeDisabled();
    fireEvent.click(dialog.getByLabelText("Beleidigend oder verletzend"));
    fireEvent.click(dialog.getByLabelText("Ada auch blockieren"));
    fireEvent.click(dialog.getByRole("button", { name: "Melden" }));
    expect(await screen.findByText("Danke für deine Meldung")).toBeInTheDocument();
    expect(changes(sent).at(-1)!.body).toEqual({ reason: "offensive", note: "", block: true });
  });

  it("offers no report on one's own message and hides what a blocked person wrote", async () => {
    const { sent } = mockFetch({
      ...base,
      "/api/v1/conversations/c1/messages": {
        messages: [said("m0", "Mine", { author_id: me.ID, author_name: "Test Admin" }), said("m1", "", { blocked: true })],
        more: false, pending: false,
      },
      "/api/v1/blocks": { blocked: ["h1"] },
      "DELETE /api/v1/blocks/h1": {},
    });
    show();
    expect(await screen.findByText(/Nachricht einer blockierten Person/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Melden" })).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Nicht mehr blockieren" }));
    await waitFor(() => expect(changes(sent).map((x) => x.method)).toEqual(["DELETE"]));
  });

  it("takes no message for a person who is blocked", async () => {
    mockFetch({
      ...base,
      "/api/v1/conversations/c1": { ...group, kind: "direct", title: "", members: [mine, ada] },
      "/api/v1/blocks": { blocked: ["h1"] },
    });
    show();
    expect(await screen.findByText(/Du hast Ada blockiert/)).toBeInTheDocument();
    expect(screen.queryByRole("textbox", { name: "Nachricht schreiben" })).toBeNull();
  });
});
