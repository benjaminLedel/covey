import { beforeEach, describe, expect, it } from "vitest";
import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { mockFetch, renderWithProviders, useGerman } from "../test/render";
import OrgRepository from "./OrgRepository";

const CONNECTION = {
  provider: "gitlab", url: "https://git.example.org/acme/config", branch: "main", subdir: "org", has_token: true,
  applied_commit: "", applied_at: null, applied_by: "", last_error: "", last_error_at: null,
};
const COMMIT = "0123456789abcdef0123456789abcdef01234567";
const PLAN = {
  commit: { id: COMMIT, title: "Zwei Agenten mehr" }, fingerprint: "f1", kept: ["agent bo"], warnings: ["agents/ada: there is no seat"],
  steps: [{ op: "add", object: "agent ada" }, { op: "change", object: "department Support", detail: "color" }],
};
const at = "/api/v1/org/repository";

describe("OrgRepository", () => {
  beforeEach(() => useGerman());

  it("steht ohne Verbindung nur dort, wo sie eingerichtet wird", async () => {
    mockFetch({ [at]: { connection: null } });
    const { qc, unmount } = renderWithProviders(<OrgRepository always={false} />);
    await waitFor(() => expect(qc.getQueryData(["org-repository"])).toBeTruthy());
    expect(screen.queryByText("Verbundenes Repository")).toBeNull();
    unmount();
    renderWithProviders(<OrgRepository always />);
    expect(await screen.findByRole("button", { name: "Verbinden" })).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Änderungen ansehen" })).toBeNull();
  });

  it("behält das Token, solange niemand ein neues eingibt", async () => {
    const { sent } = mockFetch({ [at]: { connection: CONNECTION }, [`PUT ${at}`]: { connection: CONNECTION } });
    renderWithProviders(<OrgRepository always />);
    await userEvent.click(await screen.findByRole("button", { name: "Verbindung ändern" }));
    const dialog = within(screen.getByRole("dialog"));
    await userEvent.clear(dialog.getByLabelText("Branch"));
    await userEvent.type(dialog.getByLabelText("Branch"), "live");
    await userEvent.click(dialog.getByRole("button", { name: "Verbinden" }));
    await waitFor(() => expect(sent).toHaveLength(1));
    expect(sent[0].body).toEqual({ url: CONNECTION.url, provider: "gitlab", branch: "live", subdir: "org" });
  });

  it("zeigt, was sich ändert, und wendet genau das an", async () => {
    const { sent } = mockFetch({
      [at]: { connection: CONNECTION }, [`POST ${at}/plan`]: PLAN, [`POST ${at}/commits/${COMMIT}/apply`]: { changes: 2, warnings: [] },
    });
    renderWithProviders(<OrgRepository always={false} />);
    await userEvent.click(await screen.findByRole("button", { name: "Änderungen ansehen" }));
    const dialog = within(await screen.findByRole("dialog"));
    expect(dialog.getByText("agent ada")).toBeInTheDocument();
    expect(dialog.getByText("agents/ada: there is no seat")).toBeInTheDocument();
    await userEvent.click(dialog.getByRole("button", { name: "2 Änderungen anwenden" }));
    expect(await dialog.findByText("2 Änderungen angewendet.")).toBeInTheDocument();
    expect(sent.at(-1)).toMatchObject({ path: `/org/repository/commits/${COMMIT}/apply`, body: { fingerprint: "f1" } });
  });
});
