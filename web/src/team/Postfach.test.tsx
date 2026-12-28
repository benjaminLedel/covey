import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import { useState } from "react";
import type { AgentMailbox } from "../api";
import MailServer from "../pages/MailServer";
import { PostfachInhalt, vorschlag } from "./Postfach";
import { renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());
afterEach(() => vi.unstubAllGlobals());

const daten = (rest: Partial<AgentMailbox> = {}): AgentMailbox => ({ domain: "", may_change: true, mailbox: null, ...rest });
const box = { address: "mira@agents.example", system: "email", automatic: true, wake: "known" as const };

function Seite({ d }: { d: AgentMailbox }) {
  const [offen, setOffen] = useState(false);
  return (
    <>
      <button onClick={() => setOffen(true)}>neu</button>
      <PostfachInhalt agentId="a1" name="Mira Jäger" daten={d} offen={offen} onOffen={setOffen} entfernen={(key, los) => <button onClick={los}>{key}</button>} />
    </>
  );
}

const antworten = (map: Record<string, unknown> = {}) => {
  const calls: [string, string, unknown][] = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      const key = `${init?.method ?? "GET"} ${url.replace("/api/v1", "")}`;
      calls.push([init?.method ?? "GET", url, init?.body ? JSON.parse(init.body as string) : null]);
      return new Response(JSON.stringify(map[key] ?? {}), { status: 200 });
    }),
  );
  return calls;
};

it("makes the part before the @ out of a name", () => {
  expect(["Mira Jäger", "Größe 7", "Bo-Smith ", "美咲"].map(vorschlag)).toEqual(["mira.jaeger", "groesse.7", "bo.smith", ""]);
});

it("creates an address in one step where a server is connected (#984)", async () => {
  const calls = antworten();
  renderWithProviders(<Seite d={daten({ domain: "agents.example" })} />);
  fireEvent.click(screen.getByText("neu"));
  expect(screen.getByLabelText(/Name vor dem @/)).toHaveValue("mira.jaeger");
  expect(screen.getByText("@agents.example")).toBeInTheDocument();
  fireEvent.change(screen.getByLabelText(/Name vor dem @/), { target: { value: "mira" } });
  fireEvent.click(screen.getByRole("button", { name: "Adresse anlegen" }));
  await waitFor(() => expect(calls).toHaveLength(1));
  expect(calls[0]).toEqual(["POST", "/api/v1/agents/a1/mailbox", { name: "mira" }]);
});

it("finds the servers of an address and connects it", async () => {
  const calls = antworten({
    "POST /agents/a1/mailbox/find": { imap: { host: "imap.example.org", port: 993, security: "tls" }, smtp: { host: "smtp.example.org", port: 465, security: "tls" } },
  });
  renderWithProviders(<Seite d={daten()} />);
  fireEvent.click(screen.getByText("neu"));
  expect(screen.queryByRole("tablist")).toBeNull(); // nothing to choose from
  fireEvent.change(screen.getByLabelText("E-Mail-Adresse"), { target: { value: "mira@example.org" } });
  fireEvent.click(screen.getByRole("button", { name: "Server suchen" }));
  expect(await screen.findByLabelText("Posteingang (IMAP)")).toHaveValue("imap.example.org");
  const knopf = screen.getByRole("button", { name: "Testen und verbinden" });
  expect(knopf).toBeDisabled();
  fireEvent.change(screen.getByLabelText("Passwort"), { target: { value: "geheim" } });
  fireEvent.click(knopf);
  await waitFor(() => expect(calls).toHaveLength(2));
  expect(calls[1]).toEqual(["PUT", "/api/v1/agents/a1/mailbox", {
    address: "mira@example.org", user: "", password: "geheim", checked: false,
    imap: { host: "imap.example.org", port: 993, security: "tls" }, smtp: { host: "smtp.example.org", port: 465, security: "tls" },
  }]);
});

it("says where a password does not help", async () => {
  antworten({ "POST /agents/a1/mailbox/find": { microsoft: true } });
  renderWithProviders(<Seite d={daten()} />);
  fireEvent.click(screen.getByText("neu"));
  fireEvent.change(screen.getByLabelText("E-Mail-Adresse"), { target: { value: "mira@example.org" } });
  fireEvent.click(screen.getByRole("button", { name: "Server suchen" }));
  expect(await screen.findByText(/liegt bei Microsoft 365/)).toBeInTheDocument();
  expect(screen.queryByLabelText("Passwort")).toBeNull();
});

it("shows the address and its state, changes whose mail counts, and takes it away", async () => {
  const calls = antworten();
  const { unmount } = renderWithProviders(<Seite d={daten({ mailbox: { ...box, error: "login refused" } })} />);
  expect(screen.getByText("mira@agents.example")).toBeInTheDocument();
  expect(screen.getByText(/nicht erreichbar: login refused/)).toBeInTheDocument();
  fireEvent.change(screen.getByLabelText("Diese Mails werden zu Aufgaben"), { target: { value: "all" } });
  fireEvent.click(screen.getByText("mailbox"));
  await waitFor(() => expect(calls.map((c) => c[0])).toEqual(expect.arrayContaining(["PATCH", "DELETE"])));
  expect(calls.find((c) => c[0] === "PATCH")?.[2]).toEqual({ wake: "all" });
  unmount();
  renderWithProviders(<Seite d={daten({ may_change: false, mailbox: box })} />);
  expect(screen.getByLabelText("Diese Mails werden zu Aufgaben")).toBeDisabled();
  expect(screen.queryByText("mailbox")).toBeNull();
});

it("connects a mail server and keeps the key that is stored", async () => {
  const calls = antworten({ "GET /org/mail-server": { server: { kind: "mailcow", domain: "agents.example", api: "https://mail.example.org" } } });
  renderWithProviders(<MailServer />);
  expect(await screen.findByText(/mailcow · Verbunden für agents.example/)).toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Ändern" }));
  expect(screen.getByLabelText(/API-Schlüssel/)).toHaveAttribute("placeholder", expect.stringContaining("Gespeichert"));
  fireEvent.change(screen.getByLabelText("Domain der Adressen"), { target: { value: "team.example" } });
  fireEvent.click(screen.getByRole("button", { name: "Testen und verbinden" }));
  await waitFor(() => expect(calls.find((c) => c[0] === "PUT")).toBeTruthy());
  expect(calls.find((c) => c[0] === "PUT")).toEqual(["PUT", "/api/v1/org/mail-server", { kind: "mailcow", domain: "team.example", api: "https://mail.example.org" }]);
});

it("asks for both app registrations at Microsoft, and disconnects only when sure", async () => {
  const calls = antworten({ "GET /platform/mail-server": { server: null } });
  const { unmount } = renderWithProviders(<MailServer platform />);
  fireEvent.click(await screen.findByRole("button", { name: "Testen und verbinden" }));
  fireEvent.change(screen.getByLabelText("Server"), { target: { value: "microsoft" } });
  const los = screen.getAllByRole("button", { name: "Testen und verbinden" }).at(-1)!;
  for (const [label, value] of [["Domain der Adressen", "example.org"], [/legt|anlegt/, "t:a:s"], [/für die Postfächer/, "t:b:s"], [/Lizenz \(skuId\)/, "x"]] as const) {
    fireEvent.change(screen.getByLabelText(label), { target: { value } });
    expect(los).toBeDisabled();
  }
  fireEvent.change(screen.getByLabelText(/Land/), { target: { value: "DE" } });
  expect(los).toBeEnabled();
  unmount();
  antworten({ "GET /org/mail-server": { server: { kind: "mailcow", domain: "agents.example" } } });
  renderWithProviders(<MailServer />);
  fireEvent.click(await screen.findByRole("button", { name: "Trennen" }));
  expect(screen.queryByRole("button", { name: "Trennen" })).toBeNull();
  expect(calls.some((c) => c[0] === "DELETE")).toBe(false);
});
