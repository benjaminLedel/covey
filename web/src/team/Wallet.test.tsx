import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import { useState } from "react";
import type { AgentWallet } from "../api";
import { KaufAnsicht, WalletInhalt, cents, kaufVon } from "./Wallet";
import { renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());
afterEach(() => vi.unstubAllGlobals());

const daten = (rest: Partial<AgentWallet> = {}): AgentWallet => ({ provider: "trial", trial: true, may_change: true, wallet: null, used: 0, purchases: [], ...rest });

function Seite({ d }: { d: AgentWallet }) {
  const [offen, setOffen] = useState(false);
  return (
    <>
      <button onClick={() => setOffen(true)}>neu</button>
      <WalletInhalt agentId="a1" name="Mira" daten={d} offen={offen} onOffen={setOffen} entfernen={(key, los) => <button onClick={los}>{key}</button>} />
    </>
  );
}

const mitschrift = () => {
  const calls: [string, string, unknown][] = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      calls.push([init?.method ?? "GET", url, init?.body ? JSON.parse(init.body as string) : null]);
      return new Response("{}", { status: 200 });
    }),
  );
  return calls;
};

it("reads amounts as people write them", () => {
  expect(["50", "49,90", "49.9", "0", "1.000,00", "-5", "x", "1,234"].map(cents)).toEqual([5000, 4990, 4990, null, null, null, null, null]);
});

it("sets a wallet that asks until shops are named (#983)", async () => {
  const calls = mitschrift();
  renderWithProviders(<Seite d={daten()} />);
  expect(screen.getByText(/Mira kann noch nichts kaufen/)).toBeInTheDocument();
  fireEvent.click(screen.getByText("neu"));
  const fragen = screen.getByLabelText("Vor jedem Kauf fragen");
  expect(fragen).toBeChecked();
  expect(fragen).toBeDisabled();
  const speichern = screen.getByRole("button", { name: "Speichern" });
  fireEvent.change(screen.getByLabelText("Höchstens pro Kauf"), { target: { value: "viel" } });
  expect(screen.getByText(/50 oder 49,90/)).toBeInTheDocument();
  expect(speichern).toBeDisabled();
  fireEvent.change(screen.getByLabelText("Höchstens pro Kauf"), { target: { value: "49,90" } });
  fireEvent.change(screen.getByLabelText("Höchstens pro Monat"), { target: { value: "200" } });
  fireEvent.change(screen.getByLabelText(/Shops/), { target: { value: "shop.example.org\n\n example.com " } });
  fireEvent.click(fragen);
  fireEvent.click(speichern);
  await waitFor(() => expect(calls).toHaveLength(1));
  expect(calls[0]).toEqual(["PUT", "/api/v1/agents/a1/wallet", { currency: "EUR", per_purchase: 4990, per_month: 20000, ask: false, merchants: ["shop.example.org", "example.com"] }]);
});

it("shows the state and the purchases, and takes the wallet away", async () => {
  const calls = mitschrift();
  const kauf = (i: number, status: string) => ({ id: `${i}`, site: "shop.example.org", amount: 1250, currency: "EUR", purpose: `Papier ${i}`, status, last4: "5556", at: "2026-12-20T10:00:00Z" });
  renderWithProviders(
    <Seite
      d={daten({
        wallet: { currency: "EUR", per_purchase: 5000, per_month: 20000, ask: false, merchants: ["shop.example.org"] },
        used: 1250,
        purchases: ["sent", "open", "asked", "approved", "refused", "failed"].map((s, i) => kauf(i, s)),
      })}
    />,
  );
  expect(screen.getByText(/12,50\s€ von 200,00\s€ in diesem Monat/)).toBeInTheDocument();
  expect(screen.getByText(/kauft ohne Rückfrage · shop.example.org/)).toBeInTheDocument();
  expect(screen.getByText(/Testkarten/)).toBeInTheDocument();
  expect(screen.queryByText("Papier 5")).not.toBeInTheDocument();
  fireEvent.click(screen.getByText("Alle zeigen"));
  expect(screen.getByText("Papier 5")).toBeInTheDocument();
  expect(screen.getByText(/· nicht gekauft/)).toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "wallet" }));
  await waitFor(() => expect(calls[0]?.slice(0, 2)).toEqual(["DELETE", "/api/v1/agents/a1/wallet"]));
});

it("only shows it to whoever may not change it", () => {
  renderWithProviders(<Seite d={daten({ may_change: false, wallet: { currency: "CHF", per_purchase: 100, per_month: 200, ask: true, merchants: [] } })} />);
  expect(screen.queryByRole("button", { name: "wallet" })).not.toBeInTheDocument();
  expect(screen.getByText(/fragt vor jedem Kauf · in jedem Shop/)).toBeInTheDocument();
});

it("says what a yes to a purchase is about", () => {
  const a = { id: "1", agent_id: "a1", action: "browser:pay", params: { site: "shop.example.org", amount: "23.90", currency: "EUR", purpose: "Zwei Pakete Papier" }, status: "pending", requested_at: "" };
  expect(kaufVon({ ...a, action: "browser:click" })).toBeNull();
  expect(kaufVon({ ...a, params: null })).toBeNull();
  renderWithProviders(<KaufAnsicht kauf={kaufVon(a)!} name="Mira" />);
  expect(screen.getByText(/23,90\s€/)).toBeInTheDocument();
  expect(screen.getByText("Zwei Pakete Papier")).toBeInTheDocument();
  expect(screen.getByText(/diesen einen Kauf/)).toBeInTheDocument();
});
