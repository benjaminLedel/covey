import type { ReactElement } from "react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter, Route, Routes } from "react-router";
import { render } from "@testing-library/react";
import { vi } from "vitest";
import i18n from "../i18n";
import type { Principal } from "../api";

// Shared scaffolding for component tests: the same providers as the app
// (query cache, router, i18n), only on a short leash — no retries, no cache
// across test boundaries. Without this TanStack Query retries failed
// requests, and a test waits seconds for an error it has long been
// expecting.
export function renderWithProviders(
  ui: ReactElement,
  opts: { route?: string; path?: string } = {},
) {
  const qc = new QueryClient({
    defaultOptions: {
      queries: { retry: false, gcTime: 0, staleTime: 0 },
      mutations: { retry: false },
    },
  });
  const route = opts.route ?? "/";
  const path = opts.path ?? "*";
  return {
    qc,
    ...render(
      <QueryClientProvider client={qc}>
        <MemoryRouter initialEntries={[route]}>
          <Routes>
            <Route path={path} element={ui} />
          </Routes>
        </MemoryRouter>
      </QueryClientProvider>,
    ),
  };
}

// The UI is bilingual; tests assert against the German texts. Without this
// pin the result would depend on what localStorage held last — a test that
// depends on the developer's language is not one.
export function useGerman() {
  i18n.changeLanguage("de");
}

export const testPrincipal = (role = "org_admin", platformRole = "user"): Principal => ({
  ID: "11111111-1111-1111-1111-111111111111",
  OrgID: "22222222-2222-2222-2222-222222222222",
  Email: "test@covey.local",
  DisplayName: "Test Admin",
  Role: role,
  AccountID: "33333333-3333-3333-3333-333333333333",
  // Default is deliberately "user": the instance level is the exception, not
  // the norm — a test that needs it says so (FR-003).
  PlatformRole: platformRole,
});

/** A route answered with an error: the status and the sentence the server gives
    with it. */
export class Refusal {
  constructor(
    readonly status: number,
    readonly error: string,
  ) {}
}
export const refuse = (status: number, error: string) => new Refusal(status, error);

/** What went over the wire to change something: everything but the reads. */
export type Sent = { method: string; path: string; body: unknown };

/** The control a form names. Many forms put the label beside its field without
    linking the two; then it is the control right after it, in the same box, or in the one around it. */
export function control(label: string | RegExp, within: HTMLElement = document.body) {
  const hit = [...within.querySelectorAll("label")].find((l) => {
    const text = (l.textContent ?? "").trim();
    return typeof label === "string" ? text === label || text.startsWith(label) : label.test(text);
  });
  if (!hit) throw new Error(`no label ${label}`);
  const inBox = (box: HTMLElement | null | undefined) => box?.querySelector("input, select, textarea");
  const next = hit.nextElementSibling;
  const after = next?.matches("input, select, textarea") ? next : null;
  const el = hit.control ?? after ?? inBox(hit.parentElement) ?? inBox(hit.parentElement?.parentElement);
  if (!el) throw new Error(`no control beside ${label}`);
  return el as HTMLInputElement;
}

// mockFetch answers requests by path pattern. The test says what the server
// returns; anything unanswered is loud (404 + recorded), so a forgotten
// endpoint stands out instead of passing quietly as an empty list.
//
// A value may be a function: it is asked each time, so an answer can change
// after a write. `refuse(…)` as the value makes the server say no.
export function mockFetch(routes: Record<string, unknown>) {
  const unmatched: string[] = [];
  const calls: string[] = [];
  const sent: Sent[] = [];
  const fn = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = typeof input === "string" ? input : input.toString();
    const method = (init?.method ?? "GET").toUpperCase();
    calls.push(`${method} ${url}`);
    if (method !== "GET") {
      const raw = init?.body;
      sent.push({
        method,
        path: url.replace("/api/v1", ""),
        body: typeof raw === "string" ? JSON.parse(raw) : raw,
      });
    }

    for (const [pattern, body] of Object.entries(routes)) {
      const [pMethod, pPath] = pattern.includes(" ") ? pattern.split(" ") : ["GET", pattern];
      if (method !== pMethod) continue;
      // Compare the path without its query. A pattern WITH "?" checks the query
      // too — as a prefix, because the caller appends more parameters
      // (sorting, page size). Patterns with a query therefore belong BEFORE the
      // one without: the first match wins.
      const target = pPath.includes("?") ? url : url.split("?")[0];
      if (target === pPath || target.endsWith(pPath) || (pPath.includes("?") && url.includes(pPath))) {
        const answer = typeof body === "function" ? body() : body;
        if (answer instanceof Refusal) {
          return new Response(JSON.stringify({ error: answer.error }), { status: answer.status });
        }
        return new Response(JSON.stringify(answer), {
          status: 200,
          headers: { "Content-Type": "application/json" },
        });
      }
    }
    unmatched.push(`${method} ${url}`);
    return new Response(JSON.stringify({ error: "nicht gemockt" }), { status: 404 });
  });
  vi.stubGlobal("fetch", fn);
  return { calls, unmatched, sent };
}
