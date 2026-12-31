import { fireEvent, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import type { Agent } from "../api";
import { renderWithProviders, useGerman } from "../test/render";
import Selbst from "./Selbst";

beforeEach(() => useGerman());
afterEach(() => vi.unstubAllGlobals());

const ada = { id: "a1", slug: "ada", display_name: "Ada", independence: "", asked_30d: 7 } as Agent;

const antworten = (status = 200, body: unknown = { ok: true }) => {
  const calls: unknown[] = [];
  vi.stubGlobal("fetch", vi.fn(async (url: string, init?: RequestInit) => {
    calls.push([init?.method, url.replace("/api/v1", ""), JSON.parse(init?.body as string)]);
    return new Response(JSON.stringify(body), { status });
  }));
  return calls;
};

it("stores the position when the slider is let go, once", async () => {
  const calls = antworten();
  renderWithProviders(<Selbst agent={ada} darf />);
  expect(screen.getByText(/Freigaben, Budget und Zugänge gelten.*30 Tagen: 7/)).toBeTruthy();
  const regler = screen.getByRole("slider");
  expect(regler.getAttribute("aria-valuetext")).toBe("Fragt im Zweifel");
  fireEvent.change(regler, { target: { value: "2" } });
  expect(calls).toEqual([]);
  expect(screen.getByText(/Ada nimmt die naheliegende Lösung/)).toBeTruthy();
  fireEvent.pointerUp(regler);
  await waitFor(() => expect(calls).toEqual([["PATCH", "/agents/a1/independence", { independence: "decide" }]]));
});

it("goes back and says why when it is refused", async () => {
  antworten(403, { error: "may not" });
  renderWithProviders(<Selbst agent={ada} darf />);
  const regler = screen.getByRole("slider");
  fireEvent.change(regler, { target: { value: "3" } });
  fireEvent.keyUp(regler);
  await screen.findByText("may not");
  expect((regler as HTMLInputElement).value).toBe("1");
});

it("is only shown to somebody who may not change it", () => {
  renderWithProviders(<Selbst agent={{ ...ada, independence: "carry" }} darf={false} />);
  expect((screen.getByRole("slider") as HTMLInputElement).disabled).toBe(true);
  expect(screen.getByText(/Ada zieht die Arbeit durch/)).toBeTruthy();
});
