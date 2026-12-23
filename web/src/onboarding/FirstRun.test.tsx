import { describe, it, expect, beforeEach, vi } from "vitest";
import { screen, render, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router";
import App from "../App";
import { merkeSprache } from "../i18n";
import { useGerman, testPrincipal } from "../test/render";

/* The first sign-in asks once how much somebody wants to see (#864): a full
   page before the app, gone for good once a level is stored. */

function renderApp(route: string) {
  const qc = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: 0, staleTime: 0 } } });
  return render(
    <QueryClientProvider client={qc}>
      <MemoryRouter initialEntries={[route]}>
        <App />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

const SETUP_OPEN = {
  engine_done: false,
  org_done: false,
  people_done: false,
  engines: [],
  org_name: "Beispiel GmbH",
  org_description: "",
  llm_available: false,
};

/* A signed-in server. Everything the shell asks for besides the session and
   the setup state is beside the point here. */
function server(role: string, setup: object, mine: object = {}) {
  const calls: string[] = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = typeof input === "string" ? input : input.toString();
      calls.push(init?.method === "PUT" ? `PUT ${url} ${String(init.body)}` : url);
      const body = url.includes("/auth/me")
        ? { ...testPrincipal(role), ...mine }
        : url.includes("/setup/state")
          ? setup
          : url.includes("/onboarding")
            ? { steps: [], done: true }
            : url.includes("/version")
              ? { version: "test", commit: "0000000", go: "", built_at: "", dirty: false }
              : [];
      return new Response(JSON.stringify(body), { status: 200, headers: { "Content-Type": "application/json" } });
    }),
  );
  return calls;
}

beforeEach(() => {
  useGerman();
  merkeSprache("de");
  vi.stubGlobal(
    "EventSource",
    class {
      close() {}
      addEventListener() {}
    },
  );
  vi.stubGlobal("matchMedia", () => ({ matches: false, addEventListener() {}, removeEventListener() {} }));
});

describe("die Frage beim ersten Anmelden", () => {
  it("steht einmal vor der Oberfläche und merkt sich die Wahl", async () => {
    const calls = server("member", SETUP_OPEN);
    renderApp("/agents");

    expect(await screen.findByRole("heading", { name: "Wie viel möchtest du sehen?" })).toBeInTheDocument();
    expect(screen.getByText("Du kannst diese Ansicht jederzeit wechseln.")).toBeInTheDocument();
    // A member may not set up: the setup state is not even asked for.
    expect(calls.some((u) => u.includes("/setup/state"))).toBe(false);

    await userEvent.click(screen.getByRole("button", { name: /^Technisch/ }));

    expect(localStorage.getItem("covey.level")).toBe("tech");
    expect(calls).toContain('PUT /api/v1/auth/me/level {"level":"tech"}');
    await waitFor(() =>
      expect(screen.queryByRole("heading", { name: "Wie viel möchtest du sehen?" })).not.toBeInTheDocument(),
    );
  });

  it("fragt nicht, was das Konto schon weiß, und übernimmt es", async () => {
    server("member", SETUP_OPEN, { Level: "tech" });
    renderApp("/agents");
    await waitFor(() => expect(localStorage.getItem("covey.level")).toBe("tech"));
    expect(screen.queryByRole("heading", { name: "Wie viel möchtest du sehen?" })).not.toBeInTheDocument();
  });

  it("gibt dem Konto, was in diesem Browser gewählt war", async () => {
    localStorage.setItem("covey.level", "simple");
    const calls = server("member", SETUP_OPEN, { Level: "" });
    renderApp("/agents");
    await waitFor(() => expect(calls).toContain('PUT /api/v1/auth/me/level {"level":"simple"}'));
    expect(screen.queryByRole("heading", { name: "Wie viel möchtest du sehen?" })).not.toBeInTheDocument();
  });

  it("nimmt für ein anderes Konto nicht, was hier jemand gewählt hat", async () => {
    localStorage.setItem("covey.level", "simple");
    localStorage.setItem("covey.level.account", "somebody-else");
    const calls = server("member", SETUP_OPEN, { Level: "" });
    renderApp("/agents");
    expect(await screen.findByRole("heading", { name: "Wie viel möchtest du sehen?" })).toBeInTheDocument();
    expect(calls.some((c) => c.startsWith("PUT"))).toBe(false);
  });

  it("kommt nicht wieder, wenn schon gewählt ist", async () => {
    localStorage.setItem("covey.level", "simple");
    server("member", SETUP_OPEN);
    renderApp("/agents");

    await waitFor(() => expect(document.querySelector(".tm-rail, .sidebar")).not.toBeNull());
    expect(screen.queryByRole("heading", { name: "Wie viel möchtest du sehen?" })).not.toBeInTheDocument();
  });

  it("führt in einer frischen Organisation in die Einrichtung, die selbst danach fragt", async () => {
    server("org_admin", SETUP_OPEN);
    renderApp("/agents");

    expect(await screen.findByRole("heading", { name: "Wie sollen wir dich nennen?" })).toBeInTheDocument();
    expect(screen.getByText("Schritt 1 von 5 · Über dich")).toBeInTheDocument();
  });

  it("fragt eine Administration, die längst eingerichtet hat, nur nach der Ansicht", async () => {
    server("org_admin", { ...SETUP_OPEN, closed: true });
    renderApp("/agents");

    expect(await screen.findByRole("heading", { name: "Wie viel möchtest du sehen?" })).toBeInTheDocument();
    expect(screen.queryByText(/Schritt 1 von/)).not.toBeInTheDocument();
  });

  it("stellt sich nicht vor den Kopplungslink", async () => {
    server("member", SETUP_OPEN);
    renderApp("/pair?code=ABC123");

    await waitFor(() => expect(document.body.textContent).not.toBe(""));
    expect(screen.queryByRole("heading", { name: "Wie viel möchtest du sehen?" })).not.toBeInTheDocument();
  });
});
