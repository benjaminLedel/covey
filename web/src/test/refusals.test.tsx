import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import type { Agent, ConversationMessage } from "../api";
import WorkspaceNotice from "../components/WorkspaceNotice";
import { OrgAccessSettings } from "../components/AgentAccess";
import Diagnostics from "../pages/Diagnostics";
import Notes, { Board } from "../pages/Notes";
import { PushSettings, ReachSettings, RecordingSettings, TriageSettings } from "../pages/Org";
import Secrets from "../pages/Secrets";
import Setup from "../pages/Setup";
import Templates from "../pages/Templates";
import VoicePage from "../pages/VoicePage";
import { AgentSecrets } from "../pages/agent/AgentSecrets";
import { AgentTooling } from "../pages/agent/Tooling";
import { Backlog } from "../pages/agent/Backlog";
import { AgentActions } from "../pages/agent/Head";
import { AgentSettingsPane } from "../pages/agent/Settings";
import { TargetSetupWizard } from "../pages/targets/SetupWizard";
import Gespraech from "../team/Gespraech";
import Thread from "../team/Thread";
import { control, mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "./render";

/* What the server refuses is said where it was asked for, and what is shown
   afterwards is what the server holds (#969). */

beforeEach(() => {
  useGerman();
  vi.stubGlobal("confirm", () => true);
});

const at = "2026-01-05T10:00:00Z";
const me = testPrincipal();
const no = (error: string) => refuse(403, error);
const press = async (name: string | RegExp, i = 0) => fireEvent.click((await screen.findAllByRole("button", { name }))[i]);
const said = async (text: string) => {
  await waitFor(() => expect(screen.getAllByRole("alert").map((a) => a.textContent)).toContain(text));
  return screen.getAllByRole("alert").find((a) => a.textContent === text)!;
};
const source = { "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false } };

describe("A refusal around one agent", () => {
  const agent = (extra = {}) => ({ id: "a1", slug: "runa", display_name: "Runa", hired_at: at, status: "working", ...extra }) as unknown as Agent;

  it("says that the agent was not stopped", async () => {
    mockFetch({ "POST /api/v1/agents/a1/kill": no("may not stop") });
    renderWithProviders(<AgentActions agent={agent()} role="org_admin" />);
    await press("Stoppen");
    await said("may not stop");
    expect(screen.getByRole("button", { name: "Stoppen" })).toBeInTheDocument();
  });

  it("says what became of its secrets, at the one it concerns", async () => {
    const secret = (key: string, ids: string[] = []) => ({ key, prefix: "", sensitive: false, value: "v", agent_ids: ids, values: [] });
    mockFetch({
      "/api/v1/agents/a1/secrets": [secret("own_url"), secret("own_token")],
      "/api/v1/secrets": [secret("org_token", ["a1"])],
      "DELETE /api/v1/secrets/org_token/agents/a1": no("still needed"),
      "DELETE /api/v1/agents/a1/secrets/own_token": no("may not delete"),
      "PATCH /api/v1/agents/a1/secrets/own_token": no("may not protect"),
      "PUT /api/v1/agents/a1/secrets/new_key": no("vault is sealed"),
    });
    renderWithProviders(<AgentSecrets agentId="a1" />);
    const card = (await screen.findByText("own_token")).closest(".card") as HTMLElement;
    fireEvent.click(within(card).getByRole("button", { name: "Schützen" }));
    expect(card).toContainElement(await said("may not protect"));
    fireEvent.click(within(card).getByRole("button", { name: "Löschen" }));
    expect(card).toContainElement(await said("may not delete"));
    await press("Zuweisung entfernen");
    await said("still needed");
    fireEvent.change(control("Key"), { target: { value: "new_key" } });
    fireEvent.change(control("Wert"), { target: { value: "x" } });
    await press("Speichern");
    await said("vault is sealed");
    expect(control("Key")).toHaveValue("new_key");
  });

  it("says that its tools were not saved and keeps the selection", async () => {
    mockFetch({
      ...source,
      "/api/v1/targets": [{ name: "weather", label: "Weather", kind: "mcp", enabled: true, manifest: { tools: [{ name: "forecast" }, { name: "alarm" }] } }],
      "/api/v1/agents/a1/tools/weather": [],
      "PUT /api/v1/agents/a1/tools/weather": no("not your agent"),
    });
    renderWithProviders(<AgentTooling agentId="a1" canManage canSecrets canSetUp />, { route: "/agents/a1?sub=mcp" });
    fireEvent.click(await screen.findByRole("radio", { name: "Nur ausgewählte" }));
    fireEvent.click(screen.getByRole("checkbox", { name: "alarm" }));
    await press("Speichern");
    await said("not your agent");
    expect(screen.getByRole("checkbox", { name: "alarm" })).not.toBeChecked();
  });

  it("shows the engine's setting the server holds, not the one that was picked", async () => {
    mockFetch({
      ...source, "/api/v1/org/profile-fields": [], "/api/v1/runtime-instances": [], "/api/v1/workplaces": [],
      "/api/v1/runtimes": [{ name: "claude-code", capabilities: { effort_levels: ["low", "high"] } }],
      "PATCH /api/v1/agents/a1/effort": no("not for this engine"),
    });
    const a = agent({ runtime: "claude-code", effort: "low", model: "", runner_tags: [], services: [], identities: {}, custom: {} });
    renderWithProviders(<AgentSettingsPane sub="allgemein" agent={a} editable canManage canSecrets isSecurity={false} />);
    const effort = async () => (await screen.findByRole("option", { name: "high" })).closest("select")!;
    fireEvent.change(await effort(), { target: { value: "high" } });
    await said("not for this engine");
    expect(await effort()).toHaveValue("low");
  });

  it("says why its board stays as it is", async () => {
    const task = (id: string, state: string) => ({ id, agent_id: "a1", title: `Task ${id}`, body: "", state, priority: 3, origin: "manual", stage_id: "s1", created_at: at, updated_at: at });
    const answers = Object.fromEntries(["cancel", "retry", "archive"].map((v) => [`POST /api/v1/tasks/${v === "cancel" ? "t1" : "t2"}/${v}`, no(`may not ${v}`)]));
    mockFetch({
      "/api/v1/agents/a1/backlog": [task("t1", "open"), task("t2", "failed")],
      "/api/v1/agents/a1/stages": [{ id: "s1", name: "Inbox", color: "", position: 0 }, { id: "s2", name: "Later", color: "", position: 1 }],
      "/api/v1/tasks/t1/notes": [], "/api/v1/tasks/t2/notes": [], "/api/v1/version": {},
      ...answers,
      "POST /api/v1/agents/a1/backlog/cleanup": no("may not clean up"),
      "POST /api/v1/agents/a1/tasks": no("may not add"),
      "POST /api/v1/tasks/t1/stage": no("may not move"),
      "PATCH /api/v1/stages/s1": no("may not rename"),
      "DELETE /api/v1/stages/s2": no("column is in use"),
    });
    const { container } = renderWithProviders(<Backlog agentId="a1" canManage onShowRecording={() => {}} />);
    const card = async (id: string) => (await screen.findByText(`Task ${id}`)).closest(".kc") as HTMLElement;
    const first = await card("t1");
    fireEvent.click(first);
    await press("Verwerfen");
    expect(first).toContainElement(await said("may not cancel"));
    const second = await card("t2");
    fireEvent.click(second);
    await press("Erneut einplanen");
    expect(second).toContainElement(await said("may not retry"));
    await press("Archivieren");
    await said("may not archive");
    await press(/^Aufräumen/);
    await said("may not clean up");
    fireEvent.dragStart(first);
    fireEvent.drop(container.querySelectorAll(".kcol")[1]);
    await said("may not move");
    expect(container.querySelectorAll(".kcol")[0]).toContainElement(await card("t1"));
    fireEvent.change(screen.getByPlaceholderText("Titel"), { target: { value: "New" } });
    await press("Ins Backlog");
    await said("may not add");
    expect(screen.getByPlaceholderText("Titel")).toHaveValue("New");
    await press("Spalten bearbeiten");
    const name = screen.getByDisplayValue("Inbox");
    fireEvent.change(name, { target: { value: "Outbox" } });
    fireEvent.blur(name);
    await said("may not rename");
    expect(screen.getByDisplayValue("Inbox")).toBeInTheDocument();
    expect(screen.queryByDisplayValue("Outbox")).toBeNull();
    await press("Löschen", 1);
    await said("column is in use");
  });
});

describe("A refusal in the organisation's settings", () => {
  it.each([
    ["push", <PushSettings />, { "/api/v1/org/push": { preview: false }, "PATCH /api/v1/org/push": no("no") }, "on", "off"],
    ["reach", <ReachSettings me={me} />, { "/api/v1/org/chat-reach": { reach: "org" }, "PATCH /api/v1/org/chat-reach": no("no") }, "department", "org"],
    ["recording", <RecordingSettings />, { "/api/v1/org/recording-level": { level: "standard", retention_days: 30 }, "PATCH /api/v1/org/recording-level": no("no") }, "full", "standard"],
    ["triage", <TriageSettings />, { "/api/v1/org/chat-triage": { mode: "off", available: true }, "/api/v1/org/chat-config-proposals": { enabled: false }, "PATCH /api/v1/org/chat-triage": no("no") }, "on", "off"],
  ])("goes back to what the server holds (%s)", async (_name, ui, routes, picked, held) => {
    mockFetch(routes);
    renderWithProviders(ui);
    fireEvent.change(await screen.findByRole("combobox"), { target: { value: picked } });
    await said("no");
    expect(screen.getByRole("combobox")).toHaveValue(held);
  });

  it("goes back for private agents too, and says why the preview failed", async () => {
    mockFetch({
      "/api/v1/org/access/preview": no("no preview"), "PUT /api/v1/org/access": no("may not change"),
      "/api/v1/org/access": { model: "open", private_agents: "nobody", private_agent_max: 3, private_agent_budget_usd: 0 },
    });
    renderWithProviders(<OrgAccessSettings isAdmin />);
    await press("Umstellung auf eingeschränkt prüfen");
    await said("no preview");
    fireEvent.change(screen.getByLabelText("Private Agenten"), { target: { value: "member" } });
    await said("may not change");
    expect(screen.getByLabelText("Private Agenten")).toHaveValue("nobody");
  });

  it("says what became of a secret and its values", async () => {
    const value = (slot: number) => ({ slot, prefix: "", sensitive: false, value: `v${slot}`, updated_at: at });
    mockFetch({
      "/api/v1/secrets": [{ key: "shop_url", prefix: "", sensitive: false, value: "v0", agent_ids: [], values: [value(0), value(1)] }],
      "/api/v1/agents": [],
      "PUT /api/v1/secrets/new_key": no("vault is sealed"),
      "PATCH /api/v1/secrets/shop_url": no("may not change"),
      "DELETE /api/v1/secrets/shop_url/values/1": no("last good value"),
      "DELETE /api/v1/secrets/shop_url": no("an agent uses it"),
      "POST /api/v1/secrets/shop_url/values": no("too many values"),
    });
    renderWithProviders(<Secrets me={me} />);
    await screen.findByText("shop_url");
    await press("Schützen");
    await said("may not change");
    await press("Löschen");
    await said("an agent uses it");
    await press("Löschen", 2);
    await said("last good value");
    await press("Wert hinzufügen");
    fireEvent.change(control("Neuer Wert"), { target: { value: "x" } });
    await press("Hinzufügen");
    await said("too many values");
    expect(control("Neuer Wert")).toHaveValue("x");
    fireEvent.change(control("Key"), { target: { value: "new_key" } });
    fireEvent.change(control("Wert"), { target: { value: "x" } });
    await press("Speichern");
    await said("vault is sealed");
    expect(control("Key")).toHaveValue("new_key");
    await press("Ablauf eintragen");
    const day = document.querySelector("input[type=date]")!;
    fireEvent.change(day, { target: { value: "2027-01-01" } });
    fireEvent.blur(day);
    await waitFor(() => expect(screen.getAllByText("may not change")).toHaveLength(1));
  });

  it("says why a template stays", async () => {
    mockFetch({
      ...source, "DELETE /api/v1/templates/t2": no("not yours"),
      "/api/v1/templates": ["t1", "t2"].map((id) => ({ id, name: `Template ${id}`, description: "", builtin: false, created_at: at, bundle: {} })),
    });
    renderWithProviders(<Templates me={me} />);
    await press("Löschen", 1);
    expect((await said("not yours")).closest(".card")).toHaveTextContent("Template t2");
  });

  it("says that nobody has taken the obligation for the backup", async () => {
    mockFetch({
      "/api/v1/platform/doctor": { blocking: 0, findings: [{ what: "home store", detail: "not in a backup", ok: false, blocking: false }] },
      "/api/v1/platform/lint": [], "POST /api/v1/platform/doctor/home-store-backup": no("may not confirm"),
    });
    renderWithProviders(<Diagnostics me={testPrincipal("org_admin", "system_admin")} />);
    await press("Liegt in unserer Sicherung");
    await said("may not confirm");
    expect(screen.getByRole("button", { name: "Liegt in unserer Sicherung" })).toBeInTheDocument();
  });

  it.each([[false, "Einrichtung abschließen", "close"], [true, "Wieder in der Navigation zeigen", "reopen"]])("says why the setup stays (closed: %s)", async (closed, label, verb) => {
    const state = { engine_done: false, org_done: false, people_done: false, engines: [], org_name: "Example", org_description: "", llm_available: false, closed };
    mockFetch({ "/setup/state": state, "/templates": [], [`POST /setup/${verb}`]: no("may not change the setup") });
    renderWithProviders(<Setup me={me} />, { route: "/setup" });
    await press(label);
    await said("may not change the setup");
    expect(screen.getByRole("button", { name: label })).toBeInTheDocument();
  });

  it("says why somebody is still in another's workspace", async () => {
    mockFetch({
      "/api/v1/me/workspace": { owner: "ada@example.org", enabled: true, connected: true, open: true, limit_usd: 1, spent_usd: 0, renews_at: at, max_agents: 3, inspections: [] },
      "/api/v1/auth/memberships": [{ org_id: "home", org_name: "Home" }],
      "POST /api/v1/auth/switch-org": no("seat is gone"),
    });
    renderWithProviders(<WorkspaceNotice me={{ ...me, Personal: true, Inspecting: true } as typeof me} onLeave={() => {}} />);
    await waitFor(() => expect(screen.getByRole("button", { name: "Beenden" })).toBeEnabled());
    await press("Beenden");
    await said("seat is gone");
  });

  it("says why a system is not set up", async () => {
    let enabled = false;
    mockFetch({
      "/api/v1/targets/shelf/setup": () => ({ name: "shelf", label: "Shelf", enabled, credentials: [], scopes: [], agents: [], webhook: { supported: false, secret_set: false }, probe: true }),
      "PATCH /api/v1/targets/shelf": no("may not switch on"),
      "POST /api/v1/targets/shelf/probe": no("may not test"),
    });
    const first = renderWithProviders(<TargetSetupWizard name="shelf" onClose={() => {}} />);
    await press("Aktivieren");
    await said("may not switch on");
    first.unmount();
    enabled = true;
    renderWithProviders(<TargetSetupWizard name="shelf" onClose={() => {}} />);
    fireEvent.click((await screen.findAllByRole("listitem")).at(-1)!);
    await press("Verbindung testen");
    await said("may not test");
  });
});

describe("A refusal in notes and voices", () => {
  const note = { id: "n1", kind: "meeting", title: "Weekly", body: "Hello", summary: "", duration_seconds: 5, created_at: at, updated_at: at, status: "" };

  it("says why a note stays, and why it has no summary", async () => {
    mockFetch({ "/api/v1/me/notes": { summarize: true, notes: [note] }, "DELETE /api/v1/me/notes/n1": no("note is held"), "POST /api/v1/me/notes/n1/summarize": no("no model") });
    renderWithProviders(<Notes />);
    fireEvent.click(await screen.findByText("Weekly"));
    await press("Weitere Aktionen");
    fireEvent.click(screen.getByText("Zusammenfassen"));
    await said("no model");
    await press("Weitere Aktionen");
    fireEvent.click(screen.getByText("Löschen"));
    fireEvent.click(document.querySelector(".np-confirm button")!);
    await said("note is held");
    expect(screen.getByDisplayValue("Weekly")).toBeInTheDocument();
  });

  it("leaves a card in its column when it could not be moved", async () => {
    mockFetch({ "PATCH /api/v1/me/notes/n1": no("note is held") });
    const { container } = renderWithProviders(<Board notes={[note as never]} open={null} onOpen={() => {}} />);
    const columns = container.querySelectorAll(".notes-col");
    fireEvent.drop(columns[1], { dataTransfer: { getData: () => "n1" } });
    await said("note is held");
    expect(columns[0]).toHaveTextContent("Weekly");
  });

  it("says why a voice, a correction or a text stays", async () => {
    mockFetch({
      "DELETE /api/v1/voices/v1/corrections/k1": no("correction is held"),
      "DELETE /api/v1/voices/v1/documents/d1": no("text is held"),
      "DELETE /api/v1/voices/v1": no("an agent speaks with it"),
      "/api/v1/voices/v1/corrections": [{ id: "k1", source: "approval", before: "Hi", after: "Hello", created_at: at }],
      "/api/v1/voices/v1": {
        id: "v1", name: "Desk", language: "en", version: 0, exemplars: [], contrast: [], notes: [], card: "", released_card: "", words: 9, documents: 1, source: "corpus",
        purpose: "support_mail", description: "", draft_exemplars: [], corpus: [{ id: "d1", name: "letter.txt", kind: "author", words: 900, created_at: at }], tone: "", checks: [], assignable: false, agents: [],
      },
      "/api/v1/voices": [], "/api/v1/assist/status": { available: false },
    });
    const at_ = (query: string) => renderWithProviders(<VoicePage me={me} />, { route: `/voices/v1${query}`, path: "/voices/:id" });
    const first = at_("?tab=corrections");
    await screen.findByText("Hi");
    await press("Löschen");
    await said("correction is held");
    fireEvent.click(document.querySelector(".vc-more-btn")!);
    fireEvent.click(await screen.findByRole("menuitem", { name: "Löschen" }));
    await said("an agent speaks with it");
    first.unmount();
    at_("?step=corpus");
    await screen.findByText("letter.txt");
    await press("Löschen");
    await said("text is held");
  });
});

describe("A refusal in a conversation", () => {
  const member = (kind: string, id: string, name: string, extra = {}) => ({ kind, id, name, role: "member", joined_at: at, muted: false, ...extra });

  it("says why it is not muted, left or renamed", async () => {
    mockFetch({
      "PATCH /api/v1/conversations/c1/me": no("may not mute"),
      [`DELETE /api/v1/conversations/c1/members/human/${me.ID}`]: no("last owner"),
      "PATCH /api/v1/conversations/c1": no("title is taken"),
      "/api/v1/conversations/c1/messages": { messages: [] as ConversationMessage[], more: false, pending: false },
      "/api/v1/conversations/c1": { id: "c1", org_id: "o1", kind: "group", title: "Launch", created_at: at, last_message_at: at, members: [member("human", me.ID, "Me", { role: "owner" }), member("human", "h1", "Ada")] },
      "POST /api/v1/conversations/c1/read": {}, "/api/v1/org/chat-triage": { mode: "auto", available: true }, "/api/v1/org/chart": { humans: [], agents: [], departments: [] },
    });
    renderWithProviders(<Gespraech id="c1" me={me} />, { route: "/team/c/c1" });
    await screen.findByText("Launch");
    const menu = async (name: string) => {
      await press("Mehr");
      fireEvent.click(await screen.findByRole("menuitem", { name }));
    };
    await menu("Mitteilungen stumm schalten");
    await said("may not mute");
    await menu("Gruppe verlassen");
    await said("last owner");
    // It is still the conversation the server has: not muted.
    await menu("Gruppe umbenennen");
    const title = screen.getByRole("textbox", { name: /Gruppe/ });
    fireEvent.change(title, { target: { value: "Start" } });
    fireEvent.submit(title.closest("form")!);
    await said("title is taken");
    expect(title).toHaveValue("Start");
  });

  it("says why an agent's conversation is not muted and a reaction not kept", async () => {
    mockFetch({
      "/api/v1/agents/a1/thread": {
        conversation_id: "c9", muted: false, pending: false, tasks: [], marks: { t1: [{ emoji: "👍", count: 1, mine: false, who: ["chat:ada@example.org"] }] },
        entries: [{ kind: "message", id: "t1", task_id: "t1", task_title: "Invoice", task_state: "done", author: "chat:test@covey.local", text: "Please check", at }],
      },
      "/api/v1/agents/a1": { id: "a1", slug: "runa", display_name: "Runa", status: "sleeping", hired_at: at },
      "PATCH /api/v1/conversations/c9/me": no("may not mute"),
      "POST /api/v1/tasks/t1/reactions": no("task is closed"),
    });
    renderWithProviders(<Thread agentId="a1" me={me} />);
    fireEvent.click(await screen.findByTitle("ada@example.org"));
    expect((await said("task is closed")).closest("article")).toHaveTextContent("Please check");
    expect(screen.getByTitle("ada@example.org")).not.toHaveClass("meine");
    await press("Mehr");
    fireEvent.click(await screen.findByRole("menuitem", { name: "Mitteilungen stumm schalten" }));
    await said("may not mute");
  });
});
