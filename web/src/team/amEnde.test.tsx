import { act, render } from "@testing-library/react";
import { useRef } from "react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { useAmEnde } from "./amEnde";

/* jsdom lays nothing out: the heights are the test's, and so is the word that
   they changed. */
let gewachsen: () => void;
let hoehe = 0;
let griff: ReturnType<typeof useAmEnde>;

beforeEach(() => {
  vi.stubGlobal(
    "ResizeObserver",
    class {
      constructor(cb: () => void) {
        gewachsen = cb;
      }
      observe() {}
      disconnect() {}
    },
  );
});
afterEach(() => vi.unstubAllGlobals());

function Liste() {
  const verlauf = useRef<HTMLDivElement>(null);
  const inhalt = useRef<HTMLDivElement>(null);
  griff = useAmEnde(verlauf, inhalt);
  return (
    <div
      data-testid="liste"
      ref={(el) => {
        verlauf.current = el;
        if (!el) return;
        Object.defineProperty(el, "clientHeight", { configurable: true, value: 500 });
        Object.defineProperty(el, "scrollHeight", { configurable: true, get: () => hoehe });
        let top = el.scrollTop;
        Object.defineProperty(el, "scrollTop", {
          configurable: true,
          get: () => top,
          set: (v: number) => (top = Math.max(0, Math.min(v, hoehe - 500))),
        });
      }}
    >
      <div ref={inhalt} />
    </div>
  );
}

it("follows the end as the list grows, and leaves a reader further up alone (#953)", () => {
  hoehe = 1000;
  const el = render(<Liste />).getByTestId("liste");
  const wachsen = (h: number) => {
    hoehe = h;
    act(() => gewachsen());
  };
  const scrollen = (top: number) => {
    el.scrollTop = top;
    act(() => void el.dispatchEvent(new Event("scroll")));
  };
  expect(el.scrollTop).toBe(500);

  // It grew between a scroll and its event: that is not somebody scrolling.
  hoehe = 1200;
  act(() => void el.dispatchEvent(new Event("scroll")));
  act(() => gewachsen());
  expect(el.scrollTop).toBe(700);

  scrollen(300);
  expect(griff.weg).toBe(true);
  wachsen(1500);
  expect(el.scrollTop).toBe(300);

  act(() => griff.ansEnde());
  expect(griff.weg).toBe(false);
  wachsen(1600);
  expect(el.scrollTop).toBe(1100);

  // Scrolled back down by hand is at the end again.
  scrollen(200);
  scrollen(1090);
  wachsen(1700);
  expect(el.scrollTop).toBe(1200);
});
