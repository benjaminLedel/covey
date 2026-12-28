import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Workplaces from "./Workplaces";
import { control, mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const place = (name: string, extra = {}) => ({ name, label: name, description: "", image: `${name}:1`, source: "builtin", kind: "builtin", ...extra });
const own = place("shop", { label: "Shop", kind: "own", image: "registry.example.org/shop:2", available: false });
const base = {
  "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
  "/api/v1/workplaces": [place("base", { default: true, available: true, agents: [{ id: "a1", display_name: "Runa" }], stale: [{ id: "a1", display_name: "Runa" }] }), own, place("local", { available: false, build: "make local" })],
  "/api/v1/service-images": [{ id: "i1", pattern: "postgres:*", note: "tests" }],
};
const card = async (name: string) => (await screen.findByRole("heading", { name })).closest(".card") as HTMLElement;

describe("Workplaces", () => {
  it("says who works on an old image and how to get one that is missing", async () => {
    mockFetch(base);
    renderWithProviders(<Workplaces me={testPrincipal()} />);
    expect(await card("base")).toHaveTextContent("noch auf einem älteren Image: Runa");
    expect(within(await card("Shop")).getByRole("button", { name: /holen/i })).toBeEnabled();
    // No registry has what was built here.
    expect(within(await card("local")).queryByRole("button")).toBeNull();
    expect(await card("local")).toHaveTextContent("make local");
  });

  it("shows what a host said while fetching", async () => {
    mockFetch({ ...base, "POST /api/v1/workplaces/shop/pull": { image: "x", problems: ["alpha: disk is full"] } });
    renderWithProviders(<Workplaces me={testPrincipal("security")} />);
    const c = await card("Shop");
    fireEvent.click(within(c).getByRole("button", { name: /holen/i }));
    expect(await within(c).findByText("alpha: disk is full")).toBeInTheDocument();
    expect(within(c).queryByText(/^Geholt/)).toBeNull();
  });

  it("deletes one's own only after the question, and shows why it stays", async () => {
    const { sent } = mockFetch({ ...base, "DELETE /api/v1/workplaces/shop": refuse(409, "Runa works here") });
    renderWithProviders(<Workplaces me={testPrincipal()} />);
    expect(within(await card("base")).queryByRole("button", { name: "Löschen" })).toBeNull();
    fireEvent.click(within(await card("Shop")).getByRole("button", { name: "Löschen" }));
    expect(sent).toEqual([]);
    fireEvent.click(within(screen.getByRole("dialog")).getByRole("button", { name: "Löschen" }));
    expect(await screen.findByText("Runa works here")).toBeInTheDocument();
  });

  it("registers an image and keeps the form when it is refused", async () => {
    let no = true;
    const { sent } = mockFetch({ ...base, "POST /api/v1/workplaces": () => (no ? refuse(400, "name is taken") : {}) });
    renderWithProviders(<Workplaces me={testPrincipal()} />);
    await card("base");
    fireEvent.click(screen.getByRole("button", { name: "Eigenen Arbeitsplatz anlegen" }));
    fireEvent.change(control("Name (wird"), { target: { value: "shop2" } });
    fireEvent.change(control("Bezeichnung"), { target: { value: "Shop two" } });
    fireEvent.change(control(/^Image$/), { target: { value: "registry.example.org/shop2:1" } });
    const form = control(/^Image$/).form!;
    fireEvent.submit(form);
    expect(await screen.findByText("name is taken")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ name: "shop2", label: "Shop two", description: "", image: "registry.example.org/shop2:1" });
    no = false;
    fireEvent.submit(form);
    await waitFor(() => expect(screen.getByRole("button", { name: "Eigenen Arbeitsplatz anlegen" })).toBeInTheDocument());
  });

  it("allows a service image and shows a pattern the server does not take", async () => {
    let no = true;
    const { sent } = mockFetch({ ...base, "POST /api/v1/service-images": () => (no ? refuse(400, "pattern too wide") : {}), "DELETE /api/v1/service-images/i1": {} });
    renderWithProviders(<Workplaces me={testPrincipal()} />);
    const pattern = await screen.findByPlaceholderText("postgres:*");
    fireEvent.keyDown(pattern, { key: "Enter" });
    fireEvent.change(pattern, { target: { value: "*" } });
    fireEvent.click(screen.getByRole("button", { name: "Erlauben" }));
    expect(await screen.findByText("pattern too wide")).toBeInTheDocument();
    expect(pattern).toHaveValue("*");
    no = false;
    fireEvent.keyDown(pattern, { key: "Enter" });
    await waitFor(() => expect(pattern).toHaveValue(""));
    fireEvent.click(screen.getByRole("button", { name: "Entfernen" }));
    await waitFor(() => expect(sent.map((s) => `${s.method} ${s.path}`)).toEqual(["POST /service-images", "POST /service-images", "DELETE /service-images/i1"]));
  });

  it("says why a service image stays allowed", async () => {
    mockFetch({ ...base, "/api/v1/service-images": [{ id: "i1", pattern: "postgres:*" }], "DELETE /api/v1/service-images/i1": refuse(409, "an agent runs it") });
    renderWithProviders(<Workplaces me={testPrincipal()} />);
    fireEvent.click(await screen.findByRole("button", { name: "Entfernen" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("an agent runs it");
  });

  it("offers nothing to change to a role that may not", async () => {
    const { calls } = mockFetch(base);
    renderWithProviders(<Workplaces me={testPrincipal("agent_owner")} />);
    const c = await card("Shop");
    expect(within(c).getByRole("button", { name: /holen/i })).toBeDisabled();
    expect(within(c).queryByRole("button", { name: "Löschen" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Eigenen Arbeitsplatz anlegen" })).toBeNull();
    expect(calls).not.toContain("GET /api/v1/service-images");
  });
});
