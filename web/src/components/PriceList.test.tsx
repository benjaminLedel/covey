import { beforeEach, describe, expect, it } from "vitest";
import { render, screen } from "@testing-library/react";
import { PriceList } from "./PriceList";
import type { IndicatorReport } from "../api";
import { useGerman } from "../test/render";

beforeEach(() => useGerman());

const report = (extra = {}) =>
  ({
    failed: 2,
    quality: { decided: 4, denied: 1, response_seconds: 90 },
    indicators: [
      { key: "a", title: "Tickets", count: 30, prev_count: 20, unit_usd: 1.5, prev_unit_usd: 2, returned: 3, series: [1, 2] },
      { key: "b", title: "Reviews", count: 2 },
      { key: "c", title: "Letters", count: 0 },
    ],
    ...extra,
  }) as unknown as IndicatorReport;
/** The line an indicator stands in: the nearest box that also holds a number. */
const line = (title: string) => {
  let el = screen.getByText(title).parentElement!;
  while (!/\d/.test(el.textContent!.replace(title, ""))) el = el.parentElement!;
  return el;
};

describe.each([["list", false], ["strip", true]])("What the work cost, as a %s", (_, compact) => {
  it("tells a price, too few and none at all apart", () => {
    render(<PriceList rep={report()} compact={compact} />);
    expect(line("Tickets")).toHaveTextContent("30▲ 50 %");
    expect(line("Tickets")).toHaveTextContent("1,50 $ / Stück▼ 25 %");
    expect(screen.getByText("10 % zurückgekommen")).toBeInTheDocument();
    expect(line("Reviews")).not.toHaveTextContent("$");
    expect(line("Reviews")).not.toHaveTextContent("zählt nichts");
    expect(line("Letters")).toHaveTextContent("zählt nichts");
    expect(screen.getByText("Läufe ohne Ergebnis").parentElement).toHaveTextContent("2");
    expect(screen.getByText("Abgelehnt an den Gates").parentElement).toHaveTextContent("25 % (4)");
  });

  it("shows failed runs also where nothing is counted", () => {
    const { rerender } = render(<PriceList rep={report({ indicators: null })} compact={compact} />);
    expect(screen.getByText("Läufe ohne Ergebnis")).toBeInTheDocument();
    rerender(<PriceList rep={report({ indicators: null, failed: 0 })} compact={compact} />);
    expect(screen.getByText(/^Keine Kennzahlen definiert/)).toBeInTheDocument();
  });
});
