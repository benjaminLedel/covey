import { fireEvent, screen, waitFor } from "@testing-library/react";
import { Route, Routes } from "react-router";
import { afterEach, describe, expect, it, vi } from "vitest";
import i18n from "../i18n";
import { mockFetch, refuse, renderWithProviders, testPrincipal } from "../test/render";
import RunnerDetail from "./RunnerDetail";

afterEach(() => vi.unstubAllGlobals());

const host = (over: object) => ({
  id: "r1",
  kind: "remote",
  name: "host",
  created_at: "2026-01-01T00:00:00Z",
  auto_update: true,
  live: { connected: true, sandboxes: 0, outdated: false, version: "v1.0.0" },
  ...over,
});

const show = (r: object, more: Record<string, unknown> = {}) => {
  mockFetch({ "/api/v1/runners": [r], "/api/v1/workplaces": [], "/api/v1/runners/r1": r, ...more });
  renderWithProviders(
    <Routes>
      <Route path="/runners/:id" element={<RunnerDetail me={testPrincipal()} />} />
    </Routes>,
    { route: "/runners/r1?sub=maintenance" },
  );
};

describe("a runner's version", () => {
  it("offers the switch and says why the last attempt did not work", async () => {
    show(
      host({
        live: {
          connected: true,
          sandboxes: 0,
          outdated: false,
          version: "v1.0.0",
          update_error: "cannot write",
          update_error_to: "v2.0.0",
        },
      }),
    );
    const box = await screen.findByRole<HTMLInputElement>("checkbox");
    expect(box.checked).toBe(true);
    expect(screen.getByText(/v2\.0\.0.*cannot write/)).toBeTruthy();
    fireEvent.click(box);
    await waitFor(() =>
      expect(
        vi.mocked(fetch).mock.calls.some(([, o]) => o?.method === "PATCH" && String(o.body) === '{"auto_update":false}'),
      ).toBe(true),
    );
  });

  it("says why the host could not be removed", async () => {
    await i18n.changeLanguage("de");
    vi.stubGlobal("confirm", () => true);
    show(host({}), { "DELETE /api/v1/runners/r1": refuse(409, "sandboxes are running") });
    fireEvent.click(await screen.findByRole("button", { name: "Registrierung löschen" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("sandboxes are running");
  });

  it("leaves the one in the desktop app to the app", async () => {
    show(host({ owner_id: "h1" }));
    await screen.findByText("v1.0.0");
    expect(screen.queryByRole("checkbox")).toBeNull();
  });
});
