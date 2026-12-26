import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import Tasks from "./Tasks";
import { mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const agent = (id: string, name: string, extra = {}) => ({ id, slug: id, display_name: name, status: "sleeping", hired_at: "2026-01-01T00:00:00Z", ...extra });
const task = (id: string, title: string, extra = {}) => ({ id, title, agent_id: "a1", state: "open", body: "", updated_at: "2026-01-05T10:00:00Z", ...extra });
const base = {
  "/api/v1/agents": [agent("a1", "Runa"), agent("a2", "Bela")],
  "/api/v1/tasks?state=finished": [task("t9", "Invoice", { state: "done", result: "Sent **twice**." })],
  "/api/v1/tasks": [task("t1", "Refund")],
};
const takers = () => [...screen.getByLabelText("Wem geben?").querySelectorAll("option")].slice(1).map((o) => o.textContent);

describe("Everybody's tasks", () => {
  it("gives a task to a colleague and shows it", async () => {
    let list = [task("t1", "Refund")];
    const { sent } = mockFetch({
      ...base,
      "/api/v1/tasks": () => list,
      "POST /api/v1/agents/a2/tasks": () => {
        list = [...list, task("t2", "Sort the mail", { agent_id: "a2" })];
        return {};
      },
    });
    renderWithProviders(<Tasks me={testPrincipal()} />);
    const title = await screen.findByLabelText("Was ist zu tun?");
    const create = screen.getByRole("button", { name: "Anlegen" });
    fireEvent.change(title, { target: { value: " Sort the mail " } });
    expect(create).toBeDisabled();
    fireEvent.submit(title.closest("form")!);
    expect(sent).toEqual([]);
    fireEvent.change(screen.getByLabelText("Wem geben?"), { target: { value: "a2" } });
    fireEvent.click(create);
    expect(await screen.findByRole("button", { name: /^Sort the mail/ })).toHaveTextContent("Bela");
    expect(sent).toEqual([{ method: "POST", path: "/agents/a2/tasks", body: { title: "Sort the mail", body: "" } }]);
    expect(title).toHaveValue("");
  });

  it("keeps what was typed when the server refuses it", async () => {
    mockFetch({ ...base, "POST /api/v1/agents/a1/tasks": refuse(409, "Runa is stopped") });
    renderWithProviders(<Tasks me={testPrincipal()} />);
    const title = await screen.findByLabelText("Was ist zu tun?");
    fireEvent.change(title, { target: { value: "Refund" } });
    fireEvent.change(screen.getByLabelText("Wem geben?"), { target: { value: "a1" } });
    fireEvent.click(screen.getByRole("button", { name: "Anlegen" }));
    expect(await screen.findByText("Runa is stopped")).toBeInTheDocument();
    expect(title).toHaveValue("Refund");
  });

  it("offers only those who can take work from this person", async () => {
    mockFetch({
      ...base,
      "/api/v1/agents": [
        agent("a1", "Runa", { access: "work" }), agent("a2", "Bela", { access: "own" }), agent("a3", "Only seen", { access: "view" }),
        agent("a4", "Stopped", { access: "own", killed: true }), agent("a5", "Draft", { access: "own", hired_at: undefined }),
      ],
    });
    const { unmount } = renderWithProviders(<Tasks me={testPrincipal("auditor")} />);
    await screen.findByLabelText("Wem geben?");
    expect(takers()).toEqual(["Bela", "Runa"]);
    unmount();
    mockFetch(base);
    renderWithProviders(<Tasks me={testPrincipal("auditor")} />);
    expect(await screen.findByText("Runa")).toBeInTheDocument();
    expect(screen.queryByLabelText("Wem geben?")).toBeNull();
  });

  it("asks for what is finished only when it is wanted, and opens its result", async () => {
    const { calls } = mockFetch(base);
    renderWithProviders(<Tasks me={{ ...testPrincipal(), TeamSurface: true }} />);
    await screen.findByRole("button", { name: "Offen · 1" });
    expect(calls).not.toContain("GET /api/v1/tasks?state=finished");
    fireEvent.click(screen.getByRole("button", { name: "Erledigt" }));
    const row = await screen.findByRole("button", { name: /^Invoice/ });
    expect(row).toHaveTextContent("erledigt");
    expect(screen.queryByText("Refund")).toBeNull();
    fireEvent.click(row);
    expect(screen.getByText("twice").tagName).toBe("STRONG");
    expect(screen.getByRole("link", { name: "Zum Gespräch" })).toHaveAttribute("href", "/team/a1?zu=t9");
    fireEvent.click(row);
    expect(screen.queryByRole("link", { name: "Zum Gespräch" })).toBeNull();
  });

  it("does not show what a private conversation asked for", async () => {
    mockFetch({ ...base, "/api/v1/tasks": [task("t1", "", { redacted: true, body: "secret words" })] });
    renderWithProviders(<Tasks me={testPrincipal()} />);
    fireEvent.click(await screen.findByRole("button", { name: /^Aufgabe aus einem Gespräch/ }));
    expect(screen.queryByText("secret words")).toBeNull();
    expect(screen.getByRole("link", { name: "Zum Gespräch" })).toHaveAttribute("href", "/agents/a1");
  });

  it("does not call a failed list an empty one", async () => {
    let tasks: unknown = refuse(500, "database away");
    mockFetch({ ...base, "/api/v1/tasks": () => tasks });
    const { qc } = renderWithProviders(<Tasks me={testPrincipal()} />);
    expect(await screen.findByText("database away")).toBeInTheDocument();
    expect(screen.queryByText("Nichts offen.")).toBeNull();
    tasks = null;
    await qc.invalidateQueries({ queryKey: ["all-tasks"] });
    await waitFor(() => expect(screen.getByText("Nichts offen.")).toBeInTheDocument());
  });
});
