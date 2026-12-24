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
    if (init?.method === "POST") sent.push({ path, body: JSON.parse((init.body as string) || "{}") });
    const body = path.includes("/backlog")
      ? [task("now", {}), task("past", { not_before: "2026-01-02T10:00:00Z" }), task("later", { not_before: due, origin: "follow_up:mira" })]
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
    fireEvent.click(within(later).getByRole("button", { name: "Jetzt starten" }));
    await waitFor(() => expect(sent).toEqual([{ path: "/tasks/later/put-off", body: { until: null } }]));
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
