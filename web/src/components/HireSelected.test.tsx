import { describe, it, expect, beforeEach, vi } from "vitest";
import { screen, fireEvent, waitFor, render } from "@testing-library/react";
import { HireSelected, HireSelectedResult } from "./HireSelected";
import { mockFetch, renderWithProviders, useGerman } from "../test/render";
import i18n from "../i18n";
import type { Agent } from "../api";

beforeEach(() => useGerman());

const draft = (id: string, name: string) => ({ id, slug: id, display_name: name }) as Agent;

/* Several applications at once (#792): the batch goes to one route, and what
   comes back is said per draft — the hired count, and the refused ones by
   name with the server's reason. */
describe("HireSelected", () => {
  it("sends the picked ids to the batch route and hands the results on", async () => {
    const results = [
      { id: "a", ok: true },
      { id: "b", ok: false, error: "missing credentials: gitlab_token", missing_secrets: ["gitlab_token"] },
    ];
    const { calls } = mockFetch({ "POST /api/v1/applications/hire": { results, hired: 1, failed: 1 } });
    const onDone = vi.fn();
    renderWithProviders(<HireSelected picked={["a", "b"]} onDone={onDone} />);
    fireEvent.click(screen.getByText("Auswahl einstellen (2)"));
    await waitFor(() => expect(onDone).toHaveBeenCalledWith(results));
    expect(calls).toContain("POST /api/v1/applications/hire");
    const body = (vi.mocked(fetch).mock.calls[0][1] as RequestInit).body as string;
    expect(JSON.parse(body)).toEqual({ ids: ["a", "b"] });
  });

  it("cannot be pressed with nothing picked", () => {
    mockFetch({});
    renderWithProviders(<HireSelected picked={[]} onDone={() => {}} />);
    expect((screen.getByText("Auswahl einstellen (0)") as HTMLButtonElement).disabled).toBe(true);
  });

  it("says what was hired and why the others were not", () => {
    render(
      <HireSelectedResult
        drafts={[draft("a", "Bea"), draft("b", "Cem")]}
        results={[
          { id: "a", ok: true },
          { id: "b", ok: false, error: "missing credentials: gitlab_token" },
        ]}
      />,
    );
    expect(screen.getByText("1 eingestellt, 1 nicht eingestellt")).toBeTruthy();
    expect(screen.getByText("Cem — nicht bereit: missing credentials: gitlab_token")).toBeTruthy();
    expect(i18n.language).toBe("de");
  });
});
