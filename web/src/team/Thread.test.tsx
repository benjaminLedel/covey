import { beforeEach, describe, expect, it, vi } from "vitest";
import { setLevel } from "../level";
import { act, fireEvent, screen, waitFor, within } from "@testing-library/react";
import { einstiege } from "./Einstiege";
import Thread from "./Thread";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const AGENT = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";

/* A told result (#411): the conversation shows what the agent said about the
   run, and the report the run wrote stays one click away. */
describe("Thread", () => {
  it("zeigt, was der Agent zum Ergebnis sagt, und den Bericht auf Klick", async () => {
    mockFetch({
      [`/api/v1/agents/${AGENT}/thread`]: {
        entries: [
          {
            kind: "result",
            id: "t1",
            task_id: "t1",
            task_title: "Rechnung prüfen",
            task_state: "done",
            author: "agent",
            text: "## Ergebnis\n- Rechnung 4711 doppelt gebucht",
            at: "2026-09-26T10:00:00Z",
            said: "Hab nachgesehen: Die Rechnung war doppelt gebucht.",
          },
        ],
        pending: false,
        tasks: [],
        marks: {},
      },
      [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping" },
    });
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);

    expect(await screen.findByText("Hab nachgesehen: Die Rechnung war doppelt gebucht.")).toBeInTheDocument();
    const bericht = screen.getByText("Ganzer Bericht");
    const details = bericht.closest("details")!;
    expect(details.open).toBe(false);
    fireEvent.click(bericht);
    expect(details.open).toBe(true);
    expect(screen.getByText("Rechnung 4711 doppelt gebucht")).toBeInTheDocument();
  });

  it("nimmt bei einem gestoppten Agenten keine Nachricht an und sagt warum (#414)", async () => {
    mockFetch({
      [`/api/v1/agents/${AGENT}/thread`]: { entries: [], pending: false, tasks: [], marks: {} },
      [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "idle", killed: true },
    });
    const { container } = renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    expect(await screen.findByText(/Ada ist gestoppt/)).toBeInTheDocument();
    expect((container.querySelector(".tm-eingabe") as HTMLElement).hidden).toBe(true);
  });
  /* The answers an agent offers (#903). */
  const frage = (text: string, extra = {}) => ({
    kind: "question", id: "t1", task_id: "t1", task_title: "Flyer gestalten", task_state: "blocked",
    author: "agent", text, at: "2026-09-26T10:00:00Z", ...extra,
  });
  it("bietet nur an der letzten offenen Frage eine Antwort an und schickt den Vorschlag dorthin", async () => {
    mockFetch({
      [`/api/v1/agents/${AGENT}/thread`]: {
        entries: [
          frage("Welches Format?", { suggestions: ["A4"] }),
          { kind: "message", id: "t1", task_id: "t1", task_title: "Flyer gestalten", task_state: "blocked", author: "chat:test@covey.local", text: "A5", at: "2026-09-26T10:01:00Z" },
          frage("Und das Papier?", { suggestions: ["Matt", "Glänzend"] }),
        ],
        pending: false, tasks: [], marks: {},
      },
      [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "working" },
      "POST /api/v1/tasks/t1/reply": { woken: true },
    });
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    fireEvent.click(await screen.findByRole("button", { name: "Glänzend" }));
    expect(screen.queryByRole("button", { name: "A4" })).toBeNull();
    expect(screen.getAllByRole("button", { name: "Antworten" })).toHaveLength(1);
    await waitFor(() => {
      const call = vi.mocked(fetch).mock.calls.find(([url]) => String(url).endsWith("/tasks/t1/reply"));
      expect(JSON.parse(String(call?.[1]?.body))).toEqual({ text: "Glänzend" });
    });
  });
  it("leads from a question that asks for a person to the agent's browser (#959)", async () => {
    mockFetch({
      [`/api/v1/agents/${AGENT}/thread`]: { entries: [frage("Bitte bestätige das Captcha.", { browser: true })], pending: false, tasks: [], marks: {} },
      [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping", access: "own" },
    });
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    expect(await screen.findByRole("button", { name: "Zum Browser" })).toBeInTheDocument();
  });
  it("offers the form for personal details to the person the work is for only (#962)", async () => {
    const me = testPrincipal();
    const show = (whom: string) => {
      mockFetch({
        [`/api/v1/agents/${AGENT}/thread`]: { entries: [frage("Für die Bestellung.", { details: "shop.example.org/street", details_for: whom })], pending: false, tasks: [], marks: {} },
        [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping", access: "own" },
        "/api/v1/me/details": { fields: ["street"], details: {}, consents: [] },
      });
      return renderWithProviders(<Thread agentId={AGENT} me={me} />);
    };
    const other = show("somebody-else");
    await screen.findByRole("button", { name: "Antworten" });
    expect(screen.queryByRole("button", { name: "Angaben freigeben" })).toBeNull();
    other.unmount();
    show(me.ID);
    fireEvent.click(await screen.findByRole("button", { name: "Angaben freigeben" }));
    expect(screen.getByRole("dialog", { name: "Angaben für shop.example.org" })).toBeInTheDocument();
  });
  it("takes a login the agent asks for in a form, not as a message (#961)", async () => {
    mockFetch({
      [`/api/v1/agents/${AGENT}/thread`]: { entries: [frage("Für die Bestellung.", { login: "shop.example.org" })], pending: false, tasks: [], marks: {} },
      [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping", access: "own" },
      [`PUT /api/v1/agents/${AGENT}/logins`]: { site: "shop.example.org", woken: 1 },
    });
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    fireEvent.click(await screen.findByRole("button", { name: "Zugang eingeben" }));
    const form = screen.getByRole("dialog", { name: "Anmeldung für shop.example.org" });
    const save = within(form).getByRole("button", { name: "Speichern" });
    expect(save).toBeDisabled();
    fireEvent.change(within(form).getByLabelText("Benutzername oder E-Mail"), { target: { value: "ada" } });
    const passwort = within(form).getByLabelText("Passwort");
    expect(passwort).toHaveAttribute("type", "password");
    fireEvent.change(passwort, { target: { value: "geheim" } });
    fireEvent.click(save);
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    // What was typed went to one place only.
    const calls = vi.mocked(fetch).mock.calls.filter(([url, init]) => String(url).endsWith("/logins") || String(init?.body).includes("geheim"));
    expect(calls.map(([url, init]) => [String(url), init?.method, JSON.parse(String(init?.body))])).toEqual([
      [`/api/v1/agents/${AGENT}/logins`, "PUT", { site: "shop.example.org", username: "ada", password: "geheim", code_key: "" }],
    ]);
  });
  it("schickt einen Vorschlag an einer Rückfrage ohne Aufgabe als Nachricht", async () => {
    mockFetch({
      [`/api/v1/agents/${AGENT}/thread`]: {
        entries: [{ kind: "answer", id: "a1", task_title: "", task_state: "", author: "agent", text: "Was für eine Veranstaltung?", at: "2026-09-26T10:00:00Z", suggestions: ["Sommerfest"] }],
        pending: false, tasks: [], marks: {},
      },
      [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping" },
      [`POST /api/v1/agents/${AGENT}/messages`]: { message: { id: "m1" } },
    });
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    fireEvent.click(await screen.findByRole("button", { name: "Sommerfest" }));
    await waitFor(() => {
      const call = vi.mocked(fetch).mock.calls.find(([url, init]) => String(url).endsWith("/messages") && init?.method === "POST");
      const b = call?.[1]?.body;
      expect(b instanceof FormData ? b.get("text") : JSON.parse(String(b)).text).toBe("Sommerfest");
    });
  });
  it("schickt eine angehängte Datei mit der Nachricht ab (#647)", async () => {
    mockFetch({
      [`/api/v1/agents/${AGENT}/thread`]: { entries: [], pending: false, tasks: [], marks: {} },
      [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping" },
      [`POST /api/v1/agents/${AGENT}/messages`]: { message: { id: "m1" } },
    });
    const { container } = renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    await screen.findByText(/Noch nichts mit Ada besprochen/);
    const datei = new File(["id,title\n1,Login"], "export.csv", { type: "text/csv" });
    fireEvent.change(container.querySelector('input[type="file"]')!, { target: { files: [datei] } });
    fireEvent.change(container.querySelector(".tm-eingabe textarea")!, { target: { value: "Hier der Export." } });
    fireEvent.click(screen.getByRole("button", { name: "Senden" }));

    const fetchMock = vi.mocked(fetch);
    const gesendet = () => fetchMock.mock.calls.find(([url, init]) => String(url).endsWith("/messages") && init?.method === "POST");
    await waitFor(() => expect(gesendet()).toBeDefined());
    const [, init] = gesendet()!;
    expect(init?.body).toBeInstanceOf(FormData);
    const form = init!.body as FormData;
    expect(form.get("text")).toBe("Hier der Export.");
    expect((form.get("file") as File).name).toBe("export.csv");
  });
  it("nimmt eine gewählte Datei auch an, wenn React die Änderung später ausführt (#652)", async () => {
    mockFetch({
      [`/api/v1/agents/${AGENT}/thread`]: { entries: [], pending: false, tasks: [], marks: {} },
      [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping" },
    });
    const { container } = renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    await screen.findByText(/Noch nichts mit Ada besprochen/);
    const eingabe = container.querySelector('input[type="file"]') as HTMLInputElement;
    // As in a browser: clearing the value empties the file list.
    const datei = new File(["a,b"], "export.csv", { type: "text/csv" });
    let geleert = false;
    Object.defineProperty(eingabe, "files", { configurable: true, get: () => (geleert ? [] : [datei]) });
    Object.defineProperty(eingabe, "value", { configurable: true, get: () => "", set: () => { geleert = true; } });
    // A state update already pending in the same batch: React then runs the
    // file updater later instead of at once — the page's normal case.
    act(() => {
      fireEvent.change(container.querySelector(".tm-eingabe textarea")!, { target: { value: "Hier der Export." } });
      fireEvent.change(eingabe);
    });
    expect(await screen.findByText("export.csv")).toBeInTheDocument();
  });

  /* The steps of a piece of work, by the reader's level (#864). */
  describe("Schritte je Ansicht", () => {
    const ev = (id: number, payload: unknown) => ({ id, agent_id: AGENT, task_id: "t1", kind: "runtime", payload, created_at: "2026-09-26T09:59:00Z" });
    const routes = () => ({
      [`/api/v1/agents/${AGENT}/thread`]: {
        entries: [
          { kind: "message", id: "m1", task_id: "t1", task_title: "Export prüfen", task_state: "done", author: "chat:test@covey.local", text: "Bitte den Export prüfen.", at: "2026-09-26T09:58:00Z" },
          { kind: "result", id: "t1", task_id: "t1", task_title: "Export prüfen", task_state: "done", author: "agent", text: "Der Export stimmt.", at: "2026-09-26T10:00:00Z" },
        ],
        pending: false,
        tasks: [],
        marks: {},
      },
      [`/api/v1/agents/${AGENT}/recording`]: [
        ev(1, { type: "assistant", message: { content: [{ type: "tool_use", id: "a", name: "Bash", input: { command: "pytest tests/test_export.py" } }] } }),
        ev(2, { type: "user", message: { content: [{ type: "tool_result", tool_use_id: "a", content: "6 passed" }] } }),
        ev(3, { type: "assistant", message: { content: [{ type: "tool_use", id: "b", name: "Read", input: { file_path: "export/csv.py" } }] } }),
        ev(4, { type: "user", message: { content: [{ type: "tool_result", tool_use_id: "b", content: "…" }] } }),
      ],
      [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping" },
    });

    it("zeigt auf Einfach keine Schritte und fragt die Aufzeichnung nicht ab", async () => {
      setLevel("simple");
      mockFetch(routes());
      renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
      expect(await screen.findByText("Der Export stimmt.")).toBeInTheDocument();
      expect(screen.queryByText(/Schritte/)).not.toBeInTheDocument();
      expect(vi.mocked(fetch).mock.calls.some(([url]) => String(url).includes("/recording"))).toBe(false);
    });

    it("zeigt auf Standard eine Zeile mit der Zahl, die sich aufklappt", async () => {
      mockFetch(routes());
      renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
      const zeile = await screen.findByRole("button", { name: "2 Schritte" });
      expect(zeile).toHaveAttribute("aria-expanded", "false");
      expect(screen.queryByText("Bash")).not.toBeInTheDocument();
      fireEvent.click(zeile);
      expect(screen.getByText("Bash")).toBeInTheDocument();
      expect(screen.getByText("Read")).toBeInTheDocument();
      /* The command belongs to the technical level. */
      expect(screen.queryByText("pytest tests/test_export.py")).not.toBeInTheDocument();
    });

    it("zeigt auf Technisch jeden Schritt mit seinem Befehl", async () => {
      setLevel("tech");
      mockFetch(routes());
      renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
      expect(await screen.findByText("pytest tests/test_export.py")).toBeInTheDocument();
      expect(screen.getByText("export/csv.py")).toBeInTheDocument();
      expect(screen.getByRole("button", { name: "2 Schritte" })).toHaveAttribute("aria-expanded", "true");
    });
  });

  it("shows suggestions above the field and sends one with a click (#928)", async () => {
    mockFetch({
      [`/api/v1/agents/${AGENT}/thread`]: { entries: [], pending: false, tasks: [], marks: {} },
      [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping" },
      [`POST /api/v1/agents/${AGENT}/messages`]: {},
    });
    const { container } = renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    const help = await screen.findByRole("button", { name: "Was kannst du für mich tun?" });
    // Something of one's own takes their place, and gives it back.
    const field = container.querySelector(".tm-eingabe textarea") as HTMLTextAreaElement;
    fireEvent.change(field, { target: { value: "Hallo" } });
    expect(screen.queryByRole("group", { name: "Vorschläge" })).toBeNull();
    fireEvent.change(field, { target: { value: "" } });
    expect(help).toBeDefined();
    fireEvent.click(screen.getByRole("button", { name: "Was kannst du für mich tun?" }));
    await waitFor(() =>
      expect(vi.mocked(fetch).mock.calls.some(([url, init]) => init?.method === "POST" && String(url).endsWith("/messages"))).toBe(true),
    );
    expect(field.value).toBe("");
  });

  it("offers what fits the moment (#928)", () => {
    const lage = { leer: false, laeuft: false, eigene: false };
    expect(einstiege({ ...lage, laeuft: true })).toEqual(["progress"]);
    expect(einstiege({ ...lage, leer: true })).toEqual(["help"]);
    // After an answer: only what was written for it (#933).
    expect(einstiege(lage)).toEqual([]);
    expect(einstiege({ ...lage, leer: true, eigene: true })).toEqual([]);
  });

});
