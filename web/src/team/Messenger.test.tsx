import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { OrgMessengerSettings } from "../components/OrgMessengers";
import Messenger from "../pages/platform/Messenger";
import { mockFetch, renderWithProviders, useGerman } from "../test/render";
import { MeineMessenger } from "./Messenger";

const LINK = { name: "Ada", everything: true, linked_at: "2026-12-01T10:00:00Z" };
const MINE = "/api/v1/me/messengers";
const ORG = "/api/v1/org/messengers";
const TOKEN = "messenger.telegram_token";

const sent = () =>
  vi.mocked(fetch).mock.calls
    .filter(([, init]) => init?.method && init.method !== "GET")
    .map(([url, init]) => [init!.method, String(url).replace("/api/v1", ""), init!.body ? JSON.parse(String(init!.body)) : undefined]);

/* Writing with the agents from a messenger (#987). */
describe("Messenger", () => {
  beforeEach(() => {
    useGerman();
    vi.restoreAllMocks();
  });

  it("links with an address of one's own and says where messages are kept", async () => {
    mockFetch({ [MINE]: [{ channel: "telegram", available: true }], [`POST ${MINE}/telegram`]: { url: "https://t.me/covey_test_bot?start=abc", expires_at: "" } });
    renderWithProviders(<MeineMessenger />);
    const tg = within(await screen.findByRole("group", { name: "Telegram" }));
    expect(tg.getByText(/wird bei Telegram gespeichert/)).toBeInTheDocument();
    expect(tg.queryByRole("checkbox")).toBeNull();
    fireEvent.click(tg.getByRole("button", { name: "Verbinden" }));
    expect(await tg.findByRole("link", { name: "Telegram öffnen" })).toHaveAttribute("href", "https://t.me/covey_test_bot?start=abc");
    expect(tg.getByRole("status")).toHaveTextContent("zehn Minuten");
  });

  it("changes what is sent, and disconnects after a second click", async () => {
    mockFetch({
      [MINE]: [{ channel: "telegram", available: true, link: LINK }],
      [`PATCH ${MINE}/telegram`]: [{ channel: "telegram", available: true, link: { ...LINK, everything: false } }],
      [`DELETE ${MINE}/telegram`]: [{ channel: "telegram", available: true }],
    });
    renderWithProviders(<MeineMessenger />);
    expect(await screen.findByText("Telegram: Ada")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("checkbox"));
    await waitFor(() => expect(screen.getByRole("checkbox")).not.toBeChecked());
    fireEvent.click(screen.getByRole("button", { name: "Trennen" }));
    expect(sent()).toEqual([["PATCH", "/me/messengers/telegram", { everything: false }]]);
    fireEvent.click(screen.getByRole("button", { name: /wirklich/i }));
    expect(await screen.findByRole("button", { name: "Verbinden" })).toBeInTheDocument();
    expect(screen.queryByText("Telegram: Ada")).toBeNull();
  });

  it("stays away without a messenger, and says when a link leads nowhere", async () => {
    mockFetch({ [MINE]: [] });
    const { container, unmount } = renderWithProviders(<MeineMessenger />);
    await waitFor(() => expect(fetch).toHaveBeenCalled());
    expect(container).toBeEmptyDOMElement();
    unmount();
    mockFetch({ [MINE]: [{ channel: "telegram", available: false, link: LINK }] });
    renderWithProviders(<MeineMessenger />);
    expect(await screen.findByText(/im Moment keinen Agenten/)).toBeInTheDocument();
  });

  it("lets the organisation allow it, approvals only with it", async () => {
    mockFetch({ [ORG]: { channels: [], approvals: false, offered: ["telegram"] }, [`PUT ${ORG}`]: { channels: ["telegram"], approvals: false, offered: ["telegram"] } });
    renderWithProviders(<OrgMessengerSettings canEdit />);
    const allow = await screen.findByLabelText("Telegram erlauben");
    const approvals = screen.getByLabelText("Dort auch Freigaben erteilen");
    expect(approvals).toBeDisabled();
    fireEvent.click(allow);
    await waitFor(() => expect(approvals).toBeEnabled());
    expect(sent()).toEqual([["PUT", "/org/messengers", { approvals: false, channels: ["telegram"] }]]);
    fireEvent.click(approvals);
    await waitFor(() => expect(sent()[1]).toEqual(["PUT", "/org/messengers", { channels: ["telegram"], approvals: true }]));
  });

  it("shows the switch to others without letting them turn it", async () => {
    mockFetch({ [ORG]: { channels: ["telegram"], approvals: false, offered: ["telegram"] } });
    renderWithProviders(<OrgMessengerSettings canEdit={false} />);
    for (const box of await screen.findAllByRole("checkbox")) expect(box).toBeDisabled();
  });

  it("takes the operator's token and says which bot answers", async () => {
    mockFetch({ "/api/v1/platform/messengers": { telegram: { bot: "covey_test_bot", trouble: "another program reads this bot" } }, [`PUT /api/v1/platform/settings/${TOKEN}`]: {} });
    renderWithProviders(<Messenger settings={[{ key: TOKEN, set: true, secret: true } as never]} />);
    expect(await screen.findByText("Verbunden als @covey_test_bot")).toBeInTheDocument();
    expect(screen.getByRole("alert")).toHaveTextContent("another program reads this bot");
    fireEvent.change(screen.getByLabelText("Token des Bots"), { target: { value: " 12345:abc " } });
    fireEvent.click(screen.getByRole("button", { name: "Speichern" }));
    await waitFor(() => expect(sent()).toEqual([["PUT", `/platform/settings/${TOKEN}`, { value: "12345:abc" }]]));
    await waitFor(() => expect(screen.getByLabelText("Token des Bots")).toHaveValue(""));
    fireEvent.click(screen.getByRole("button", { name: "Entfernen" }));
    await waitFor(() => expect(sent()[1]).toEqual(["PUT", `/platform/settings/${TOKEN}`, { value: "" }]));
  });
});
