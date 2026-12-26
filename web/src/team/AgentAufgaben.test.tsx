import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import AgentAufgaben from "./AgentAufgaben";
import type { Agent, Principal } from "../api";
import { renderWithProviders, useGerman } from "../test/render";

const agent = { id: "a1", slug: "mira", display_name: "Mira", status: "sleeping", access: "own" } as unknown as Agent;
const me = { Role: "org_admin" } as unknown as Principal;
const task = (id: string, extra: object) => ({
  id, agent_id: "a1", title: `Task ${id}`, body: "", state: "open", priority: 5, origin: "manual",
  created_at: "2026-01-01T10:00:00Z", updated_at: "2026-01-01T10:00:00Z", ...extra,
});

function server() {
  const sent: { path: string; body: unknown }[] = [];
  const due = new Date(Date.now() + 2 * 86_400_000).toISOString();
  vi.stubGlobal("fetch", vi.fn(async (url: string, init?: RequestInit) => {
    const path = url.split("/api/v1")[1] ?? url;
    if (init?.method === "DELETE") {
      sent.push({ path, body: "DELETE" });
      return new Response(null, { status: 204 });
    }
    if (init?.method === "POST") sent.push({ path, body: JSON.parse((init.body as string) || "{}") });
    const body = path.includes("/backlog")
      ? [task("now", { requested_by: "h9", requester: "Bo Berg" }), task("past", { not_before: "2026-01-02T10:00:00Z", requested_by: me.ID, requester: "Ada" }), task("later", { not_before: due, origin: "follow_up:mira" })]
      : path.endsWith("/routines")
        ? [
            { id: "r1", title: "Zahlen schicken", body: "", parts: { weekdays: [1], clock: "09:00" }, next_at: due, pending: false },
            { id: "r2", title: "x", body: "", redacted: true, every_seconds: 7200, parts: {}, next_at: due, pending: true },
          ]
        : path.includes("/running") ? [] : {};
    return new Response(JSON.stringify(body), { status: 200, headers: { "Content-Type": "application/json" } });
  }));
  return { sent, due };
}

const show = () =>
  renderWithProviders(<AgentAufgaben agent={agent} me={me} alle={false} zeigeAlle={() => {}} onShowRecording={() => {}} />);

describe("AgentAufgaben", () => {
  beforeEach(() => useGerman());

  it("lists what is put off by itself, and starts it at once (#956)", async () => {
    const { sent } = server();
    show();
    const later = await screen.findByRole("region", { name: "Wiedervorlage" });
    expect(within(later).getByText("Task later")).toBeInTheDocument();
    // What is due is open work like any other.
    const open = screen.getByRole("region", { name: "Offen" });
    expect(within(open).getAllByText(/^Task/).map((e) => e.textContent)).toEqual(["Task now", "Task past"]);
    // Whom the work is for, unless that is the reader (#962).
    expect(within(open).getByText(/für Bo Berg/)).toBeInTheDocument();
    expect(within(open).queryByText(/für Ada/)).toBeNull();
    fireEvent.click(within(later).getByRole("button", { name: "Jetzt starten" }));
    await waitFor(() => expect(sent).toEqual([{ path: "/tasks/later/put-off", body: { until: null } }]));
  });

  it("shows what the agent repeats, runs it now and ends it (#957)", async () => {
    vi.stubGlobal("confirm", () => true);
    const { sent } = server();
    show();
    const group = await screen.findByRole("region", { name: "Regelmäßig" });
    expect(within(group).getByText(/Montag um 09:00/)).toBeInTheDocument();
    expect(within(group).getByText(/alle 2 h/)).toBeInTheDocument();
    // From somebody else's conversation: that it repeats, not what.
    expect(within(group).getByText("Aufgabe aus einem Gespräch")).toBeInTheDocument();
    const [run, busy] = within(group).getAllByRole("button", { name: "Jetzt ausführen" });
    expect(busy).toBeDisabled();
    fireEvent.click(run);
    await waitFor(() => expect(sent).toHaveLength(1));
    fireEvent.click(within(group).getAllByRole("button", { name: "Beenden" })[1]);
    await waitFor(() =>
      expect(sent).toEqual([{ path: "/agents/a1/routines/r1/run", body: {} }, { path: "/agents/a1/routines/r2", body: "DELETE" }]),
    );
  });

  it("moves it to another time (#956)", async () => {
    const { sent, due } = server();
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Verschieben" }));
    const field = screen.getByLabelText("Wann") as HTMLInputElement;
    expect(new Date(field.value).getTime()).toBe(Math.floor(Date.parse(due) / 60_000) * 60_000);
    const next = new Date(Date.now() + 5 * 86_400_000);
    next.setHours(9, 0, 0, 0);
    const p = (n: number) => String(n).padStart(2, "0");
    fireEvent.change(field, { target: { value: `${next.getFullYear()}-${p(next.getMonth() + 1)}-${p(next.getDate())}T09:00` } });
    fireEvent.click(screen.getByRole("button", { name: "Speichern" }));
    await waitFor(() => expect(sent).toEqual([{ path: "/tasks/later/put-off", body: { until: next.toISOString() } }]));
  });
});
