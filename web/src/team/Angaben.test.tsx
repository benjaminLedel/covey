import { fireEvent, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { AngabenDialog, MeineAngaben } from "./Angaben";
import { mockFetch, renderWithProviders, useGerman } from "../test/render";

const MINE = {
  fields: ["first_name", "street", "email"],
  details: { first_name: "Ada", email: "ada@example.org" },
  consents: [{ id: "c1", agent_id: "a1", agent: "Mira", site: "shop.example.org", fields: ["first_name", "street"] }],
};

const sent = () =>
  vi.mocked(fetch).mock.calls
    .filter(([, init]) => init?.method && init.method !== "GET")
    .map(([url, init]) => [init!.method, String(url), init!.body ? JSON.parse(String(init!.body)) : undefined]);

/* A person's own details (#962). */
describe("Angaben", () => {
  beforeEach(() => useGerman());

  it("shares what was asked for and entered, once or always", async () => {
    mockFetch({ "/api/v1/me/details": MINE, "POST /api/v1/tasks/t1/details": {} });
    const onClose = vi.fn();
    renderWithProviders(<AngabenDialog agentId="a1" name="Mira" taskId="t1" wish="shop.example.org/first_name,street" onClose={onClose} />);
    expect(screen.getByRole("dialog", { name: "Angaben für shop.example.org" })).toBeInTheDocument();
    await waitFor(() => expect(screen.getByLabelText("Vorname")).toHaveValue("Ada"));
    expect(screen.queryByLabelText("E-Mail")).toBeNull();
    // Emptied is left out, not sent as an empty value.
    fireEvent.change(screen.getByLabelText("Vorname"), { target: { value: " " } });
    expect(screen.getByRole("button", { name: "Einmal verwenden" })).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Straße und Hausnummer"), { target: { value: "Kranichweg 47" } });
    fireEvent.click(screen.getByRole("button", { name: "Einmal verwenden" }));
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    expect(sent()).toEqual([["POST", "/api/v1/tasks/t1/details", { always: false, details: { street: "Kranichweg 47" } }]]);
  });

  it("keeps what is stored and withdraws what was allowed", async () => {
    mockFetch({ "/api/v1/me/details": MINE, "PUT /api/v1/me/details": {}, "DELETE /api/v1/me/details/consents/c1": {} });
    renderWithProviders(<MeineAngaben />);
    const save = await screen.findByRole("button", { name: "Speichern" });
    expect(save).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Straße und Hausnummer"), { target: { value: "Kranichweg 47" } });
    fireEvent.click(save);
    await screen.findByText("Gespeichert.");
    expect(sent()).toEqual([["PUT", "/api/v1/me/details", { first_name: "Ada", email: "ada@example.org", street: "Kranichweg 47" }]]);
    expect(screen.getByText("Mira auf shop.example.org")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Erlaubnis zurücknehmen" }));
    await waitFor(() => expect(sent()).toHaveLength(2));
    expect(sent()[1].slice(0, 2)).toEqual(["DELETE", "/api/v1/me/details/consents/c1"]);
  });
});
