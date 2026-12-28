import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { OrgChart } from "./OrgChart";
import type { OrgChart as Chart } from "../../api";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../../test/render";

beforeEach(() => {
  useGerman();
  vi.stubGlobal("ResizeObserver", class { observe() {} disconnect() {} });
});

const at = "2026-01-01T00:00:00Z";
const human = (id: string, name: string, extra = {}) => ({ id, display_name: name, role: "member", ...extra });
const agent = (id: string, name: string, extra = {}) => ({ id, slug: name.toLowerCase(), display_name: name, status: "sleeping", hired_at: at, ...extra });
const chart = {
  humans: [human("h1", "Ada", { department_id: "d1" }), human("h2", "Grace", { department_id: "d1", manager_id: "h1" })],
  agents: [agent("a1", "Runa", { department_id: "d1", supervisor_id: "h1" }), agent("a2", "Silas")],
  departments: [{ id: "d1", name: "Finance", description: "", color: "", leads: [] }, { id: "d2", name: "Support", description: "", color: "", leads: [] }],
} as unknown as Chart;
const show = (props = {}) => renderWithProviders(<OrgChart chart={chart} orgName="Example" canManage {...props} />);
const edit = () => fireEvent.click(screen.getByRole("button", { name: "Bearbeiten" }));
const card = (name: string) => screen.getByRole("link", { name: new RegExp(`^${name}:`) }).closest(".orgc-node") as HTMLElement;
const deptCard = (name: string) => screen.getAllByRole<HTMLInputElement>("textbox", { name: "Name" }).find((f) => f.value === name)!.closest(".orgc-node") as HTMLElement;
const said = (text: string | RegExp) => waitFor(() => expect(screen.getByText(text, { selector: "[role=status]" })).toBeInTheDocument());

describe("Changing the org chart", () => {
  it("changes nothing until it is switched to editing", () => {
    mockFetch({});
    show();
    expect(screen.queryByRole("combobox")).toBeNull();
    expect(card("Ada").querySelector("[draggable=true]")).toBeNull();
    edit();
    expect(within(card("Ada")).getAllByRole("combobox")).toHaveLength(2);
  });

  it("offers as a superior only who can be one", () => {
    mockFetch({});
    show();
    edit();
    const bosses = (name: string) => within(within(card(name)).getByRole("combobox", { name: "Berichtet an" })).getAllByRole("option").map((o) => o.textContent);
    // Nobody below, not oneself, and a person not under an agent.
    expect(bosses("Ada")).toEqual(["— niemand —"]);
    expect(bosses("Grace")).toEqual(["— niemand —", "Ada"]);
    expect(bosses("Runa")).toEqual(["— niemand —", "Ada", "Grace"]);
  });

  it("moves an agent and clears the superior it leaves behind", async () => {
    const { sent } = mockFetch({ "PATCH /api/v1/agents/a1/supervisor": {}, "PATCH /api/v1/agents/a1/department": {} });
    show();
    edit();
    fireEvent.change(within(card("Runa")).getByRole("combobox", { name: "Abteilung" }), { target: { value: "d2" } });
    await said("Runa ist jetzt Mitglied von „Support“.");
    expect(sent.map((s) => [s.path, s.body])).toEqual([
      ["/agents/a1/supervisor", { supervisor_id: "" }],
      ["/agents/a1/department", { department_id: "d2" }],
    ]);
  });

  it("says that a move was refused", async () => {
    mockFetch({ "PATCH /api/v1/org/humans/h2/manager": refuse(409, "a circle") });
    show();
    edit();
    fireEvent.change(within(card("Grace")).getByRole("combobox", { name: "Berichtet an" }), { target: { value: "" } });
    await said("Nicht gespeichert: a circle");
  });

  it("takes a drop on a person, but not on somebody below", async () => {
    const { sent } = mockFetch({ "PATCH /api/v1/agents/a2/supervisor": {}, "PATCH /api/v1/agents/a2/department": {} });
    show();
    edit();
    const inner = (name: string) => card(name).firstElementChild!;
    fireEvent.dragStart(inner("Ada"), { dataTransfer: {} });
    fireEvent.drop(inner("Grace"), { dataTransfer: {} });
    fireEvent.dragEnd(inner("Ada"), { dataTransfer: {} });
    expect(sent).toEqual([]);
    fireEvent.dragStart(inner("Silas"), { dataTransfer: {} });
    fireEvent.dragOver(inner("Grace"), { dataTransfer: {} });
    expect(card("Grace")).toHaveTextContent("berichtet dann an Grace");
    fireEvent.drop(inner("Grace"), { dataTransfer: {} });
    await said("Silas berichtet jetzt an Grace.");
    expect(sent.map((s) => s.body)).toEqual([{ supervisor_id: "h2" }, { department_id: "d1" }]);
  });

  it("asks before somebody becomes the lead", async () => {
    const { sent } = mockFetch({ "POST /api/v1/departments/d1/leads": {} });
    show();
    edit();
    fireEvent.click(within(card("Ada")).getByRole("button", { name: "Leitung" }));
    const dialog = screen.getByRole("dialog", { name: "Leitung ändern" });
    expect(sent).toEqual([]);
    fireEvent.click(within(dialog).getAllByRole("button").at(-1)!);
    await waitFor(() => expect(sent).toEqual([{ method: "POST", path: "/departments/d1/leads", body: { kind: "human", member_id: "h1" } }]));
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  });

  it("creates, renames, colours and deletes a department", async () => {
    const { sent } = mockFetch({
      "POST /api/v1/departments": { id: "d3", name: "Sales" },
      "PATCH /api/v1/departments/d1/name": {},
      "PATCH /api/v1/departments/d1/color": {},
      "DELETE /api/v1/departments/d1": refuse(409, "still has members"),
    });
    show();
    edit();
    fireEvent.click(screen.getByRole("button", { name: "Neue Abteilung" }));
    const name = screen.getByPlaceholderText("Name der Abteilung");
    fireEvent.change(name, { target: { value: " Sales " } });
    fireEvent.submit(name);
    await said("Abteilung „Sales“ angelegt.");
    expect(screen.queryByPlaceholderText("Name der Abteilung")).toBeNull();

    const field = within(deptCard("Finance")).getByRole("textbox");
    fireEvent.change(field, { target: { value: "  " } });
    fireEvent.blur(field);
    expect(field).toHaveValue("Finance");
    fireEvent.click(within(deptCard("Finance")).getAllByRole("radio")[1]);
    fireEvent.click(within(deptCard("Finance")).getByRole("button", { name: "Löschen: Finance" }));
    const dialog = screen.getByRole("dialog", { name: "Löschen" });
    expect(dialog).toHaveTextContent("Mitglieder werden nicht gelöscht");
    fireEvent.click(within(dialog).getByRole("button", { name: "Löschen" }));
    await said("Nicht gespeichert: still has members");
    fireEvent.change(field, { target: { value: "Money" } });
    fireEvent.blur(field);
    await said("„Finance“ heißt jetzt „Money“.");
    expect(sent.map((s) => [s.method, s.path])).toEqual([
      ["POST", "/departments"], ["PATCH", "/departments/d1/color"], ["DELETE", "/departments/d1"], ["PATCH", "/departments/d1/name"],
    ]);
    expect(sent[0].body).toEqual({ name: "Sales", description: "", color: "" });
  });

  it("leaves only people movable where the configuration comes from a repository", () => {
    mockFetch({});
    show({ closed: true });
    edit();
    expect(within(card("Ada")).getAllByRole("combobox")).toHaveLength(2);
    expect(within(card("Runa")).queryByRole("combobox")).toBeNull();
    expect(screen.queryByRole("button", { name: "Neue Abteilung" })).toBeNull();
    expect(screen.queryByRole("button", { name: /^Löschen:/ })).toBeNull();
  });

  it("remembers a branch somebody closed", () => {
    mockFetch({});
    const { unmount } = show();
    fireEvent.click(within(screen.getByText("Finance").closest(".orgc-node") as HTMLElement).getByRole("button"));
    expect(screen.queryByRole("link", { name: /^Ada:/ })).toBeNull();
    unmount();
    show();
    expect(screen.queryByRole("link", { name: /^Ada:/ })).toBeNull();
    expect(screen.getByRole("link", { name: /^Silas:/ })).toBeInTheDocument();
  });
});
