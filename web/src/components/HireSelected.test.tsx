import { describe, it, expect, beforeEach, vi } from "vitest";
import { screen, fireEvent, waitFor, render } from "@testing-library/react";
import { useState } from "react";
import { HireSelected, HireSelectedResult, SelectAllApplications } from "./HireSelected";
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

/* Select all (#805): one click picks every application, a second clears the
   selection, and a partial selection shows as indeterminate. */
describe("SelectAllApplications", () => {
  function Harness({ initial = [] as string[] }) {
    const [picked, setPicked] = useState<string[]>(initial);
    return (
      <>
        <SelectAllApplications ids={["a", "b", "c"]} picked={picked} onChange={setPicked} />
        <output data-testid="picked">{picked.join(",")}</output>
      </>
    );
  }
  const box = () => screen.getByRole("checkbox") as HTMLInputElement;

  it("selects every application, then deselects them", () => {
    render(<Harness />);
    expect(box().checked).toBe(false);
    fireEvent.click(screen.getByText("Alle auswählen"));
    expect(screen.getByTestId("picked").textContent).toBe("a,b,c");
    expect(box().checked).toBe(true);
    fireEvent.click(screen.getByText("Auswahl aufheben"));
    expect(screen.getByTestId("picked").textContent).toBe("");
    expect(box().checked).toBe(false);
  });

  it("is indeterminate while some are selected, and selects the rest", () => {
    render(<Harness initial={["b"]} />);
    expect(box().indeterminate).toBe(true);
    expect(box().checked).toBe(false);
    fireEvent.click(box());
    expect(screen.getByTestId("picked").textContent).toBe("a,b,c");
    expect(box().indeterminate).toBe(false);
  });

  it("hands every id to the batch hire", async () => {
    mockFetch({ "POST /api/v1/applications/hire": { results: [], hired: 3, failed: 0 } });
    function Both() {
      const [picked, setPicked] = useState<string[]>([]);
      return (
        <>
          <SelectAllApplications ids={["a", "b", "c"]} picked={picked} onChange={setPicked} />
          <HireSelected picked={picked} onDone={() => {}} />
        </>
      );
    }
    renderWithProviders(<Both />);
    fireEvent.click(screen.getByText("Alle auswählen"));
    fireEvent.click(screen.getByText("Auswahl einstellen (3)"));
    await waitFor(() => expect(vi.mocked(fetch)).toHaveBeenCalledTimes(1));
    const body = (vi.mocked(fetch).mock.calls[0][1] as RequestInit).body as string;
    expect(JSON.parse(body)).toEqual({ ids: ["a", "b", "c"] });
  });
});
