import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { AgentFiles } from "./AgentFiles";
import type { Agent } from "../api";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());

const agent = { id: "a1", slug: "ada", display_name: "Ada", status: "sleeping" } as Agent;
const entry = (path: string, extra = {}) => ({
  name: path.split("/").at(-1),
  path,
  is_dir: false,
  size: 12,
  mode: "-rw-r--r--",
  mod_time: "2026-01-02T10:00:00Z",
  ...extra,
});
const notes = entry("notes.txt");
const reports = entry("reports", { is_dir: true });
const listing = (entries: unknown[], extra = {}) => ({ path: "", exists: true, truncated: false, entries, ...extra });
const usage = { exists: false, total_bytes: 0, free_bytes: 0, checkout_bytes: 0, checkouts: [] };

const FILES = "/api/v1/agents/a1/files";
const base = { [`${FILES}/usage`]: usage, [FILES]: listing([reports, notes]) };

const show = (canWrite = true, route = "/", a = agent) =>
  renderWithProviders(<AgentFiles agent={a} canWrite={canWrite} />, { route });
const menuOf = async (name: string) => {
  fireEvent.click(await screen.findByRole("button", { name: new RegExp(`: ${name}$`) }));
  return screen.getByRole("menu");
};

describe("An agent's files", () => {
  it("deletes only after the question, which says that a folder goes with its content", async () => {
    let entries = [reports, notes];
    const { sent } = mockFetch({
      ...base,
      [FILES]: () => listing(entries),
      [`DELETE ${FILES}`]: () => {
        entries = [notes];
        return {};
      },
    });
    show();
    fireEvent.click(within(await menuOf("reports")).getByRole("menuitem", { name: "Löschen" }));
    const dialog = screen.getByRole("dialog", { name: "reports löschen" });
    expect(dialog).toHaveTextContent("samt Inhalt");
    expect(sent).toEqual([]);
    fireEvent.click(within(dialog).getByRole("button", { name: "Löschen" }));
    await waitFor(() => expect(screen.queryByText("reports")).toBeNull());
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(sent[0]).toMatchObject({ method: "DELETE", path: "/agents/a1/files?path=reports" });
  });

  it("creates a folder in the open folder and takes no name with a slash", async () => {
    const { sent } = mockFetch({ ...base, [`POST ${FILES}/dir`]: refuse(409, "folder exists") });
    show(true, "/?dir=reports");
    fireEvent.click(await screen.findByRole("button", { name: "Neu" }));
    fireEvent.click(screen.getByRole("menuitem", { name: "Neuer Ordner" }));
    const dialog = screen.getByRole("dialog");
    const name = within(dialog).getByRole("textbox");
    fireEvent.change(name, { target: { value: "2026/01" } });
    expect(within(dialog).getByText(/Ein Name enthält keinen Schrägstrich/)).toBeInTheDocument();
    expect(within(dialog).getByRole("button", { name: "OK" })).toBeDisabled();
    fireEvent.change(name, { target: { value: "2026 " } });
    fireEvent.click(within(dialog).getByRole("button", { name: "OK" }));
    expect(await screen.findByText("folder exists")).toBeInTheDocument();
    expect(sent).toEqual([{ method: "POST", path: "/agents/a1/files/dir", body: { path: "reports/2026" } }]);
  });

  it("renames in place", async () => {
    const { sent } = mockFetch({ ...base, [`POST ${FILES}/move`]: {} });
    show();
    fireEvent.click(within(await menuOf("notes.txt")).getByRole("menuitem", { name: "Umbenennen" }));
    const name = within(screen.getByRole("dialog")).getByRole("textbox");
    expect(name).toHaveValue("notes.txt");
    fireEvent.change(name, { target: { value: "ideas.txt" } });
    fireEvent.keyDown(name, { key: "Enter" });
    await waitFor(() => expect(sent).toHaveLength(1));
    expect(sent[0].body).toEqual({ from: "notes.txt", to: "ideas.txt" });
  });

  it("keeps the folders of a picked directory in the upload", async () => {
    const { sent } = mockFetch({ ...base, [`POST ${FILES}/upload`]: {} });
    const { container } = show(true, "/?dir=reports");
    await screen.findByText("notes.txt");
    const inside = new File(["x"], "jan.csv");
    Object.defineProperty(inside, "webkitRelativePath", { value: "2026/jan.csv" });
    const append = [] as string[];
    const original = FormData.prototype.append;
    FormData.prototype.append = function (this: FormData, ...args: [string, Blob, string]) {
      append.push(args[2]);
      return original.apply(this, args as never);
    } as typeof original;
    try {
      fireEvent.change(container.querySelector("input[webkitdirectory]")!, { target: { files: [inside] } });
    } finally {
      FormData.prototype.append = original;
    }
    await waitFor(() => expect(sent).toHaveLength(1));
    expect(sent[0].path).toBe("/agents/a1/files/upload?path=reports");
    expect(append).toEqual(["2026/jan.csv"]);
  });

  it("takes files dropped on the list, and none from somebody who may only read", async () => {
    const { sent } = mockFetch({ ...base, [`POST ${FILES}/upload`]: {} });
    const drop = (c: HTMLElement) =>
      fireEvent.drop(c.querySelector(".dt-liste")!, { dataTransfer: { items: [], files: [new File(["x"], "a.txt")] } });
    const reader = show(false);
    await screen.findByText("notes.txt");
    expect(screen.queryByRole("button", { name: "Neu" })).toBeNull();
    const menu = await menuOf("notes.txt");
    expect(within(menu).getAllByRole("menuitem").map((m) => m.textContent)).toEqual(["Herunterladen"]);
    drop(reader.container);
    await new Promise((r) => setTimeout(r, 20));
    expect(sent).toEqual([]);
    reader.unmount();
    const writer = show();
    await screen.findByText("notes.txt");
    drop(writer.container);
    await waitFor(() => expect(sent).toHaveLength(1));
  });

  it("asks for several files in one archive, without the ones that point out of the home", async () => {
    mockFetch({ ...base, [FILES]: listing([notes, reports, entry("etc", { is_dir: true, outside: true, symlink: "/etc" })]) });
    show();
    expect(await screen.findByRole("checkbox", { name: "etc" })).toBeDisabled();
    fireEvent.click(screen.getByRole("checkbox", { name: "notes.txt" }));
    fireEvent.click(screen.getByRole("checkbox", { name: "Alle auswählen" }));
    expect(screen.getByText("2 ausgewählt")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Als ZIP" })).toHaveAttribute("href", `${FILES}/zip?path=notes.txt&path=reports`);
  });

  it("walks into a folder and back by the path", async () => {
    const { calls } = mockFetch({ ...base, [`${FILES}?path=reports`]: listing([]), [FILES]: listing([reports]) });
    show();
    fireEvent.click(await screen.findByRole("button", { name: /^reports/ }));
    await waitFor(() => expect(calls).toContain(`GET ${FILES}?path=reports`));
    const path = screen.getByRole("navigation", { name: "Pfad" });
    expect(within(path).getByRole("button", { name: "reports" })).toHaveAttribute("aria-current", "location");
    fireEvent.click(within(path).getByRole("button", { name: "Home" }));
    await waitFor(() => expect(within(path).getByRole("button", { name: "Home" })).toHaveAttribute("aria-current", "location"));
  });

  it("saves an edit and keeps it when the server refuses", async () => {
    const { sent } = mockFetch({
      ...base,
      [`${FILES}/content`]: { ...notes, content: "old", binary: false, truncated: false },
      [`PUT ${FILES}/content`]: refuse(507, "no space left"),
    });
    show(true, "/?file=notes.txt");
    const text = await screen.findByDisplayValue("old");
    const save = screen.getByRole("button", { name: "Speichern" });
    expect(save).toBeDisabled();
    fireEvent.change(text, { target: { value: "new" } });
    fireEvent.click(save);
    expect(await screen.findByText("no space left")).toBeInTheDocument();
    expect(text).toHaveValue("new");
    expect(sent[0].body).toEqual({ path: "notes.txt", content: "new" });
  });

  it("offers no saving for a file it shows only the beginning of", async () => {
    mockFetch({ ...base, [`${FILES}/content`]: { ...notes, content: "start", binary: false, truncated: true } });
    show(true, "/?file=notes.txt");
    expect(await screen.findByDisplayValue("start")).toHaveAttribute("readonly");
    expect(screen.getByText(/^Nur der Anfang der Datei/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Speichern" })).toBeNull();
  });

  it("shows a table with separators inside quotes, and its source on request", async () => {
    mockFetch({ ...base, [`${FILES}/content`]: { ...entry("t.csv"), preview: "csv", content: 'name,note\nada,"a, ""b"""\n', binary: false, truncated: false } });
    show(true, "/?file=t.csv");
    expect(await screen.findByRole("cell", { name: 'a, "b"' })).toBeInTheDocument();
    expect(screen.getByText("1 Zeilen · 2 Spalten")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Quelltext" }));
    expect(screen.getByRole("dialog").querySelector("textarea")).toHaveValue('name,note\nada,"a, ""b"""\n');
  });

  it("says when a table is shortened, and only then", async () => {
    const table = (rows: number) => ["a,b", ...Array.from({ length: rows }, (_, i) => `${i},x`)].join("\n") + "\n";
    const answer = (rows: number) => ({ ...base, [`${FILES}/content`]: { ...entry("t.csv"), preview: "csv", content: table(rows), binary: false, truncated: false } });
    mockFetch(answer(201));
    const { unmount } = show(true, "/?file=t.csv");
    expect(await screen.findByText(/^Erste 200 Zeilen · 2 Spalten/)).toBeInTheDocument();
    unmount();
    mockFetch(answer(200));
    show(true, "/?file=t.csv");
    expect(await screen.findByText("200 Zeilen · 2 Spalten")).toBeInTheDocument();
  });

  it("warns while the agent works, and says why a home cannot be read", async () => {
    mockFetch({ ...base, [FILES]: refuse(503, "runner is not connected") });
    show(true, "/", { ...agent, status: "working" });
    expect(screen.getByText(/^Der Agent arbeitet gerade/)).toBeInTheDocument();
    expect(await screen.findByText("runner is not connected")).toBeInTheDocument();
  });

  it("points at the checkouts when the disk runs full", async () => {
    mockFetch({
      ...base,
      [FILES]: listing([], { exists: false }),
      [`${FILES}/usage`]: { exists: true, total_bytes: 1000, free_bytes: 100, checkout_bytes: 600, checkouts: [{ name: "shop", bytes: 600, mod_time: "" }] },
    });
    show();
    expect(await screen.findByText(/^Der Agent hat noch kein Home/)).toBeInTheDocument();
    expect(await screen.findByText(/\(90 %\)/)).toHaveClass("warn");
    fireEvent.click(screen.getByRole("button", { name: /^1 Checkouts/ }));
    expect(within(screen.getByRole("navigation", { name: "Pfad" })).getByRole("button", { name: "repos" })).toBeInTheDocument();
  });
});
