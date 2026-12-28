import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { useState } from "react";
import type { AgentNotices } from "../api";
import { HinweiseInhalt, hinweiseAus, NichtMehrMelden } from "./Hinweise";
import { renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());
afterEach(() => vi.unstubAllGlobals());

const daten = (rest: Partial<AgentNotices> = {}): AgentNotices => ({
  on: false, look_at: ["mail", "calendar", "conversation", "work"], begins: [], quiet_from: 20, quiet_until: 8, per_day: 3,
  mail: true, calendar: true, muted: [], lately: [], ...rest,
});

function Seite({ d }: { d: AgentNotices }) {
  const [offen, setOffen] = useState(false);
  return (
    <>
      <button onClick={() => setOffen(true)}>ändern</button>
      <HinweiseInhalt agentId="a1" name="Mira" daten={d} offen={offen} onOffen={setOffen} />
    </>
  );
}

const antworten = (map: Record<string, unknown> = {}) => {
  const calls: { was: string; body: unknown }[] = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      const was = `${init?.method ?? "GET"} ${url.replace("/api/v1", "")}`;
      calls.push({ was, body: init?.body ? JSON.parse(init.body as string) : null });
      return new Response(JSON.stringify(map[was] ?? daten({ on: true })), { status: 200 });
    }),
  );
  return calls;
};

it("is switched on with what the person chose", async () => {
  const calls = antworten();
  renderWithProviders(<Seite d={daten()} />);
  expect(screen.getByText(/meldet sich nur, wenn etwas deine Aufmerksamkeit braucht/)).toBeTruthy();
  fireEvent.click(screen.getByText("ändern"));
  const dialog = within(screen.getByRole("dialog"));
  fireEvent.click(dialog.getByLabelText("Termine der nächsten zwei Tage"));
  fireEvent.click(dialog.getByLabelText("Antworten auf Mails"));
  fireEvent.change(dialog.getByLabelText("Ruhe ab"), { target: { value: "8" } });
  expect(dialog.getByText(/keine Ruhezeit/)).toBeTruthy();
  fireEvent.click(dialog.getByRole("button", { name: "Einschalten" }));
  await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  expect(calls).toEqual([
    { was: "PUT /agents/a1/notices", body: { on: true, look_at: ["mail", "conversation", "work"], begins: ["reply"], quiet_from: 8, quiet_until: 8, per_day: 3 } },
  ]);
});

it("cannot be switched on for nothing", () => {
  antworten();
  renderWithProviders(<Seite d={daten({ look_at: ["work"] })} />);
  fireEvent.click(screen.getByText("ändern"));
  const dialog = within(screen.getByRole("dialog"));
  fireEvent.click(dialog.getByLabelText("Liegengebliebene Aufgaben"));
  expect((dialog.getByRole("button", { name: "Einschalten" }) as HTMLButtonElement).disabled).toBe(true);
});

it("says what it watches, what is missing and what it noticed", async () => {
  const calls = antworten({ "GET /me/connections": { offered: ["google"], capabilities: [], connections: [] } });
  renderWithProviders(
    <Seite
      d={daten({
        on: true, mail: false, error: "budget",
        lately: [{ id: "n1", about: "Angebot der Tischlerei", state: "begun", created_at: "2030-01-02T10:00:00Z" }],
        muted: [{ id: "m1", about: "Newsletter", created_at: "2030-01-02T10:00:00Z" }],
      })}
    />,
  );
  expect(screen.getByText(/Ruhe von 20 bis 8 Uhr, höchstens 3 am Tag/)).toBeTruthy();
  expect(screen.getByText("Das Budget von Mira ist aufgebraucht.")).toBeTruthy();
  expect(screen.getByText(/vorbereitet/)).toBeTruthy();
  expect(await screen.findByRole("button", { name: "Google" })).toBeTruthy();
  fireEvent.click(screen.getByRole("button", { name: "Wieder melden: Newsletter" }));
  fireEvent.click(screen.getByRole("button", { name: "Ausschalten" }));
  await waitFor(() => expect(calls.map((c) => c.was)).toContain("PUT /agents/a1/notices"));
  expect(calls.map((c) => c.was)).toContain("DELETE /agents/a1/notices/muted/m1");
  expect(calls.find((c) => c.was.startsWith("PUT"))?.body).toMatchObject({ on: false, per_day: 3 });
});

it("says that the account is missing where no provider is offered either", async () => {
  antworten({ "GET /me/connections": { offered: [], capabilities: [], connections: [] } });
  renderWithProviders(<Seite d={daten({ on: true, calendar: false })} />);
  expect(await screen.findByText("Für Mails und Termine braucht Mira dein Konto.")).toBeTruthy();
});

it("mutes one matter of a message", async () => {
  const calls = antworten();
  renderWithProviders(<NichtMehrMelden agentId="a1" name="Mira" liste={[{ id: "n1", about: "Angebot" }, { id: "n2", about: "Termine" }]} />);
  fireEvent.click(screen.getByRole("button", { name: "Nicht mehr melden: Angebot" }));
  expect(await screen.findByText(/Dazu meldet sich Mira nicht mehr/)).toBeTruthy();
  expect(calls[0].was).toBe("POST /agents/a1/notices/n1/mute");
  expect(screen.queryByRole("button", { name: /Angebot/ })).toBeNull();
  expect(screen.getByRole("button", { name: /Termine/ })).toBeTruthy();
});

it("reads the notices of a message and survives a broken one", () => {
  expect(hinweiseAus({ notices: '[{"id":"n1","about":"x"}]' })).toHaveLength(1);
  expect(hinweiseAus({ notices: "{" })).toEqual([]);
  expect(hinweiseAus(undefined)).toEqual([]);
});
