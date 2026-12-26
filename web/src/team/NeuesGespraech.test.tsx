import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import { useLocation } from "react-router";
import NeuesGespraech from "./NeuesGespraech";
import { mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const at = "2026-03-02T10:00:00Z";
const me = testPrincipal();
const agent = (id: string, name: string, extra = {}) => ({ id, slug: name.toLowerCase(), display_name: name, hired_at: at, ...extra });
const base = {
  "/api/v1/org/chart": {
    humans: [{ id: me.ID, display_name: "Test Admin", email: "me@example.org" }, { id: "h1", display_name: "Ada", email: "ada@example.org" }, { id: "h2", display_name: "Grace", email: "grace@example.org" }],
    agents: [agent("a1", "Runa"), agent("a2", "Faraway"), agent("a3", "Stopped", { killed: true }), agent("a4", "Candidate", { hired_at: undefined })],
    departments: [],
  },
  "/api/v1/me/reachable-agents": { reach: "department", agents: ["a1", "a3", "a4"] },
};
const Place = () => <output>{useLocation().pathname}</output>;
const show = (role = "org_admin") => {
  const onClose = vi.fn();
  renderWithProviders(<><NeuesGespraech me={testPrincipal(role)} onClose={onClose} /><Place /></>);
  return onClose;
};
const pick = async (name: RegExp) => fireEvent.click(await screen.findByRole("checkbox", { name }));

describe("Starting a conversation", () => {
  it("offers only people and agents one can write to", async () => {
    mockFetch(base);
    show();
    await screen.findByRole("checkbox", { name: /Runa/ });
    expect(screen.getAllByRole("checkbox").map((b) => b.closest("li")!.querySelector(".tm-wahl-name")!.textContent)).toEqual(["Ada", "Grace", "Runa"]);
    fireEvent.change(screen.getByRole("textbox"), { target: { value: "GRACE@" } });
    expect(screen.getAllByRole("checkbox")).toHaveLength(1);
  });

  it("opens the agent's own thread for a single agent", async () => {
    const { sent } = mockFetch({
      ...base,
      "POST /api/v1/conversations": { id: "c9", kind: "direct", members: [{ kind: "human", id: me.ID }, { kind: "agent", id: "a1" }] },
    });
    const onClose = show();
    await pick(/Runa/);
    fireEvent.click(screen.getByRole("button", { name: "Gespräch öffnen" }));
    await waitFor(() => expect(screen.getByRole("status")).toHaveTextContent("/team/a1"));
    expect(onClose).toHaveBeenCalled();
    expect(sent[0].body).toEqual({ kind: "direct", member: { kind: "agent", id: "a1" } });
  });

  it("needs a name for a group and shows why the server refused it", async () => {
    let no = true;
    const { sent } = mockFetch({ ...base, "POST /api/v1/conversations": () => (no ? refuse(403, "not allowed") : { id: "c2", kind: "group", members: [] }) });
    show();
    await pick(/Ada/);
    await pick(/Grace/);
    const start = screen.getByRole("button", { name: "Gruppe anlegen" });
    expect(start).toBeDisabled();
    fireEvent.change(screen.getByRole("textbox", { name: "Gruppenname" }), { target: { value: " Launch " } });
    fireEvent.click(start);
    expect(await screen.findByText("not allowed")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ kind: "group", title: "Launch", members: [{ kind: "human", id: "h1" }, { kind: "human", id: "h2" }] });
    no = false;
    fireEvent.click(start);
    await waitFor(() => expect(screen.getByRole("status")).toHaveTextContent("/team/c/c2"));
  });

  it("holds back a group with an agent for roles that may not hand over work", async () => {
    mockFetch(base);
    show("auditor");
    await pick(/Ada/);
    await pick(/Runa/);
    fireEvent.change(screen.getByRole("textbox", { name: "Gruppenname" }), { target: { value: "Launch" } });
    expect(screen.getByRole("button", { name: "Gruppe anlegen" })).toBeDisabled();
    expect(screen.getByText(/braucht das Recht, Arbeit von Hand zu übergeben/)).toBeInTheDocument();
    // Backspace in the empty search takes back the last one: a direct conversation again.
    fireEvent.keyDown(screen.getByRole("textbox", { name: "Personen und Kollegen suchen" }), { key: "Backspace" });
    expect(screen.getByRole("button", { name: "Gespräch öffnen" })).toBeEnabled();
  });
});
