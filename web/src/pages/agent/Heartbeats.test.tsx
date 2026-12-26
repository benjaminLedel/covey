import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import { Heartbeats } from "./Heartbeats";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../../test/render";

beforeEach(() => useGerman());

const inMinutes = (m: number) => new Date(Date.now() + m * 60_000).toISOString();
const heartbeat = (extra = {}) => ({
  name: "Check inbox",
  task: "Look for new mail.",
  every_seconds: 1800,
  in_window: true,
  last_fired_at: inMinutes(-20),
  next_run: inMinutes(10.5),
  pending: false,
  ...extra,
});
const show = (props = {}) =>
  renderWithProviders(<Heartbeats agentId="a1" canManage killed={false} {...props} />);

describe("Heartbeats", () => {
  it("runs one now, by its name, and says why when it cannot", async () => {
    const { sent } = mockFetch({
      "/api/v1/agents/a1/heartbeats": [heartbeat()],
      "POST /api/v1/agents/a1/heartbeats/Check%20inbox/fire": refuse(409, "agent has no runtime"),
    });
    show();
    expect(await screen.findByText(/^nächster Lauf in/)).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Jetzt ausführen" }));
    expect(await screen.findByText("agent has no runtime")).toBeInTheDocument();
    expect(sent.map((s) => s.path)).toEqual(["/agents/a1/heartbeats/Check%20inbox/fire"]);
  });

  it("does not start a second run while the last one is open", async () => {
    mockFetch({ "/api/v1/agents/a1/heartbeats": [heartbeat({ pending: true, next_run: inMinutes(-5) })] });
    show();
    expect(await screen.findByText(/wartet auf Abschluss der offenen Aufgabe/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Jetzt ausführen" })).toBeDisabled();
  });

  it("promises no run for a stopped agent", async () => {
    mockFetch({ "/api/v1/agents/a1/heartbeats": [heartbeat({ next_run: inMinutes(-5) })] });
    show({ killed: true });
    expect(await screen.findByText(/der Agent ist gestoppt, der Scheduler feuert nicht/)).toBeInTheDocument();
    expect(screen.queryByText(/der nächste Tick legt die Aufgabe an/)).toBeNull();
  });

  it("counts only the runs inside the time window", async () => {
    // An hour that starts in two hours, in UTC: of 48 half-hourly slots only two fall into it.
    const from = new Date(Date.now() + 2 * 3600_000);
    const clock = (d: Date) => d.toISOString().slice(11, 16);
    mockFetch({
      "/api/v1/agents/a1/heartbeats": [
        heartbeat({ window: `${clock(from)}-${clock(new Date(from.getTime() + 3600_000))}`, window_zone: "UTC", in_window: false }),
      ],
    });
    const { container } = show();
    expect(await screen.findByText(/^Außerhalb des Zeitfensters/)).toBeInTheDocument();
    expect(container.querySelectorAll('span[style*="border-radius: 50%"]')).toHaveLength(2);
  });

  it("offers nothing to start to somebody who may only look", async () => {
    mockFetch({ "/api/v1/agents/a1/heartbeats": [heartbeat({ every_seconds: undefined, daily_at: "03:00" })] });
    show({ canManage: false });
    expect(await screen.findByText(/^täglich/)).toBeInTheDocument();
    expect(screen.queryByRole("button")).toBeNull();
  });

  it("tells an agent without heartbeats from one still loading", async () => {
    mockFetch({ "/api/v1/agents/a1/heartbeats": [] });
    show();
    expect(screen.getByText("lädt …")).toBeInTheDocument();
    await waitFor(() => expect(screen.getByText(/^Keine Heartbeats definiert/)).toBeInTheDocument());
    expect(screen.queryByText("lädt …")).toBeNull();
  });
});
