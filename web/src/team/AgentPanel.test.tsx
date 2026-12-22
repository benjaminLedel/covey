import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen } from "@testing-library/react";
import Thread from "./Thread";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const AGENT = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";

const routes = (access: string) => ({
  [`/api/v1/agents/${AGENT}/thread`]: { entries: [], pending: false, tasks: [], marks: {} },
  [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping", access },
});

describe("AgentPanel", () => {
  it("öffnet sich am Namen im Kopf und schließt wieder", async () => {
    mockFetch(routes("own"));
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    const name = await screen.findByRole("button", { name: "Ada" });
    expect(name).toHaveAttribute("aria-expanded", "false");
    fireEvent.click(name);
    expect(await screen.findByRole("complementary", { name: "Alles zu Ada" })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Ganze Seite öffnen" })).toHaveAttribute("href", `/agents/${AGENT}`);
    fireEvent.click(screen.getByRole("button", { name: "Seitenleiste schließen" }));
    expect(screen.queryByRole("complementary")).not.toBeInTheDocument();
  });

  it("zeigt mit reinem Metadaten-Zugriff nur das Profil, auch wenn die Adresse mehr verlangt", async () => {
    mockFetch(routes("meta"));
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal("member")} />, { route: "/?panel=dateien" });
    const panel = await screen.findByRole("complementary", { name: "Alles zu Ada" });
    const tabs = [...panel.querySelectorAll(".tm-panel-tab")].map((b) => b.textContent);
    expect(tabs).toEqual(["Profil"]);
  });

  it("öffnet den Reiter, den die Adresse nennt", async () => {
    mockFetch(routes("own"));
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />, { route: "/?panel=aufgaben" });
    expect(await screen.findByRole("button", { name: "Aufgaben" })).toHaveAttribute("aria-current", "page");
  });
});
