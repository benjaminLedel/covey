import { useState } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import type { Agent, WorkflowProblem } from "../../api";
import Inspector from "./Inspector";
import type { Block, Doc } from "./model";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../../test/render";

beforeEach(() => useGerman());

const agent = (slug: string, name: string, extra = {}) => ({ id: slug, slug, display_name: name, hired_at: "2026-01-01T00:00:00Z", ...extra }) as unknown as Agent;
const agents = [agent("runa", "Runa"), agent("bela", "Bela", { killed: true }), agent("draft", "Draft", { hired_at: undefined })];
const block = (id: string, type: Block["type"], cfg: Block["cfg"] = {}, title = ""): Block => ({ id, type, title, cfg });
const doc = (...blocks: Block[]): Doc => ({
  meta: { name: "Refunds", scope: "", owner: "ada", mode: "steer", roles: { Desk: ["runa"] } },
  order: blocks.map((b) => b.id), blocks: Object.fromEntries(blocks.map((b) => [b.id, b])), links: [], positions: {},
});

/** The panel with the document it edits, as the page keeps it. */
let now: Doc;
const spies = { onRemoveBlock: vi.fn(), onRemoveLink: vi.fn(), onSave: vi.fn() };
function Panel({ start, selected, link = null, problems = [], dirty = true }: { start: Doc; selected: string | null; link?: number | null; problems?: WorkflowProblem[]; dirty?: boolean }) {
  const [d, setD] = useState(start);
  now = d;
  return (
    <Inspector
      doc={d} systems={["jira"]} slug="refunds" workflowId="w1" selected={selected} selectedLink={link} agents={agents} problems={problems} exitLabel={(k) => k}
      onBlock={(id, patch) => setD((x) => ({ ...x, blocks: { ...x.blocks, [id]: { ...x.blocks[id], ...patch } } }))}
      onMeta={(patch) => setD((x) => ({ ...x, meta: { ...x.meta, ...patch } }))}
      onRemoveBlock={spies.onRemoveBlock} onRemoveLink={spies.onRemoveLink}
      save={{ dirty, saving: false, version: 3, message: "", onSave: spies.onSave }}
    />
  );
}
const field = (name: string) => screen.getByLabelText(new RegExp(`^${name}`)) as HTMLInputElement;
const type = (name: string, value: string) => fireEvent.change(field(name), { target: { value } });

describe("The settings of a step", () => {
  it("puts a placeholder where the cursor stands, from what earlier steps report", () => {
    renderWithProviders(<Panel start={doc(block("a", "agent", { output: ["amount"] }), block("b", "agent", { role: "Desk", task: "Pay  now" }))} selected="b" />);
    const task = field("Aufgabe") as unknown as HTMLTextAreaElement;
    task.setSelectionRange(4, 4);
    fireEvent.click(screen.getByRole("button", { name: "{{a.amount}}" }));
    expect(now.blocks.b.cfg.task).toBe("Pay {{a.amount}} now");
    expect(screen.queryByRole("button", { name: /^\{\{b\./ })).toBeNull();
  });

  it.each(["agent", "ai"] as const)("lets a second field be typed after a comma (%s)", (kind) => {
    renderWithProviders(<Panel start={doc(block("a", kind, { output: ["x"] }))} selected="a" />);
    const output = field("Was der Kollege zurückmelden muss");
    for (const key of ", y,z") fireEvent.change(output, { target: { value: output.value + key } });
    expect(output).toHaveValue("x, y,z");
    expect(now.blocks.a.cfg.output).toEqual(["x", "y", "z"]);
  });

  it("warns when nobody of the role can take work, and says what happens then", () => {
    const start = doc(block("b", "agent", { role: "Desk" }));
    start.meta.roles.Desk = ["bela", "draft", "gone"];
    renderWithProviders(<Panel start={start} selected="b" />);
    expect(screen.getByText(/Niemand mit der Rolle Desk ist verfügbar/)).toHaveTextContent("verantwortliche Person");
    expect(["Bela", "Draft", "gone"].map((n) => screen.getByText(n, { selector: ".wf-member" }).querySelector(".wf-pill")!.textContent)).toEqual(["gestoppt", "Entwurf", "kein solcher Agent"]);
    fireEvent.click(field("Überspringen, wenn niemand"));
    expect(screen.getByText(/Niemand mit der Rolle/)).toHaveTextContent("wird übersprungen");
    fireEvent.change(screen.getByDisplayValue("Kollegen zur Rolle hinzufügen"), { target: { value: "runa" } });
    expect(now.meta.roles.Desk).toEqual(["bela", "draft", "gone", "runa"]);
    expect(screen.queryByText(/Niemand mit der Rolle/)).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "gone entfernen" }));
    expect(now.meta.roles.Desk).toEqual(["bela", "draft", "runa"]);
  });

  it("asks how work is shared only where there is somebody to share it with", () => {
    const start = doc(block("a", "agent", {}, "Draft it"), block("b", "agent", { role: "Desk" }));
    const { unmount } = renderWithProviders(<Panel start={start} selected="b" />);
    expect(screen.queryByLabelText("Wer kommt dran?")).toBeNull();
    type("Nicht dieselbe Person wie bei", "a");
    type("Zeitlimit", "4h");
    expect(now.blocks.b.cfg).toMatchObject({ notSame: "a", limit: "4h" });
    unmount();
    start.meta.roles.Desk = ["runa", "bela"];
    renderWithProviders(<Panel start={start} selected="b" />);
    type("Wer kommt dran?", "round");
    expect(now.blocks.b.cfg.pick).toBe("round");
  });

  it("takes each value of a condition once, with Enter or on leaving the field", () => {
    renderWithProviders(<Panel start={doc(block("c", "condition", { values: ["yes"], rounds: 0 }))} selected="c" />);
    const add = screen.getByPlaceholderText("Wert + Enter");
    fireEvent.change(add, { target: { value: " no " } });
    fireEvent.keyDown(add, { key: "Enter" });
    fireEvent.change(add, { target: { value: "yes" } });
    fireEvent.keyDown(add, { key: "Enter" });
    fireEvent.change(add, { target: { value: "else" } });
    fireEvent.blur(add);
    expect(now.blocks.c.cfg.values).toEqual(["yes", "no", "else"]);
    fireEvent.click(screen.getByRole("button", { name: "yes entfernen" }));
    type("Höchstens Runden", "3");
    expect(now.blocks.c.cfg).toMatchObject({ values: ["no", "else"], rounds: 3 });
  });

  it("shows an approval as the person will see it, without a button for the timeout", () => {
    renderWithProviders(<Panel start={doc(block("f", "approval", { who: "ada", ask: "Pay?", options: ["yes"] }))} selected="f" />);
    type("Frage", "Pay 40?");
    type("Wie lange warten", "2d");
    const card = document.querySelector(".wf-chatcard") as HTMLElement;
    expect(card).toHaveTextContent("Pay 40?");
    expect(within(card).getAllByRole("button").map((b) => b.textContent)).toEqual(["yes"]);
    expect(within(card).getByRole("button")).toBeDisabled();
  });

  it("runs an action as somebody who can work, with one parameter a line", () => {
    renderWithProviders(<Panel start={doc(block("x", "action"))} selected="x" />);
    expect([...field("Ausführen als").querySelectorAll("option")].map((o) => o.getAttribute("value"))).toEqual(["", "Desk", "runa"]);
    type("Ausführen als", "runa");
    type("Zielsystem", "jira");
    type("Parameter", "id: 7\nstate: closed");
    expect(now.blocks.x.cfg).toEqual({ as: "runa", system: "jira", params: ["id: 7", "state: closed"] });
  });

  it("names the webhook's address and gives a new token once, or the reason", async () => {
    let answer: unknown = refuse(409, "save the workflow first");
    const { sent } = mockFetch({ "POST /api/v1/workflows/refunds/token": () => answer });
    renderWithProviders(<Panel start={doc(block("t", "trigger"))} selected="t" />);
    type("Webhook von", "jira");
    expect(screen.getByText(new RegExp(`${location.origin}/api/webhooks/jira/workflows/w1`))).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Neuen Token erzeugen" })).toBeNull();
    fireEvent.click(field("Start per Token"));
    fireEvent.click(screen.getByRole("button", { name: "Neuen Token erzeugen" }));
    expect(await screen.findByText("save the workflow first")).toBeInTheDocument();
    answer = { enabled: true, token: "t0k3n", url: "https://covey.example.org/api/trigger/t0k3n" };
    fireEvent.click(screen.getByRole("button", { name: "Neuen Token erzeugen" }));
    expect(await screen.findByText("https://covey.example.org/api/trigger/t0k3n")).toBeInTheDocument();
    await waitFor(() => expect(screen.queryByText("save the workflow first")).toBeNull());
    expect(sent.map((s) => s.path)).toEqual(["/workflows/refunds/token", "/workflows/refunds/token"]);
  });

  it("renames and removes a step, and removes a connection", () => {
    const start = doc(block("w", "wait"), block("e", "end", {}, "Done"));
    start.links = [{ from: "w", port: "timeout", to: "e" }];
    const { unmount } = renderWithProviders(<Panel start={start} selected="w" />);
    type("Name", "Customer agrees");
    type("Warten bis", "label:ok");
    type("Höchstens", "7d");
    expect(now.blocks.w).toMatchObject({ title: "Customer agrees", cfg: { until: "label:ok", max: "7d" } });
    fireEvent.click(screen.getByRole("button", { name: "Baustein entfernen" }));
    expect(spies.onRemoveBlock).toHaveBeenCalledWith("w");
    unmount();
    renderWithProviders(<Panel start={start} selected={null} link={0} />);
    expect(screen.getByRole("heading", { name: "w → Done" })).toBeInTheDocument();
    expect(screen.getByText("Weg „timeout“.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Verbindung entfernen" }));
    expect(spies.onRemoveLink).toHaveBeenCalledWith(0);
  });
});

describe("The settings of the workflow", () => {
  it("adds a role once and shows it as unfilled", () => {
    renderWithProviders(<Panel start={doc()} selected={null} />);
    const add = screen.getByRole("button", { name: "Rolle hinzufügen" });
    fireEvent.change(screen.getByPlaceholderText("Neue Rolle, z. B. Test"), { target: { value: "Desk " } });
    expect(add).toBeDisabled();
    fireEvent.change(screen.getByPlaceholderText("Neue Rolle, z. B. Test"), { target: { value: " Review " } });
    fireEvent.click(add);
    expect(now.meta.roles).toEqual({ Desk: ["runa"], Review: [] });
    expect(screen.getByText("Review").closest("li")).toHaveTextContent("nicht besetzt");
  });

  it("can be saved only when something changed and nothing stands against it", () => {
    const first = renderWithProviders(<Panel start={doc()} selected={null} problems={[{ code: "role", step: "b", text: "has no role" }]} />);
    expect(screen.getByText("has no role").closest("li")).toHaveTextContent("b");
    expect(screen.getByRole("button", { name: "Als Version 4 speichern" })).toBeDisabled();
    first.unmount();
    const second = renderWithProviders(<Panel start={doc()} selected={null} dirty={false} />);
    expect(screen.getByRole("button", { name: "Als Version 4 speichern" })).toBeDisabled();
    second.unmount();
    renderWithProviders(<Panel start={doc()} selected={null} />);
    expect(screen.getByText("Nichts hindert diesen Ablauf am Laufen.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Als Version 4 speichern" }));
    expect(spies.onSave).toHaveBeenCalledOnce();
  });
});
