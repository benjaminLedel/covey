import { useEffect, useRef, useState } from "react";

export type Move = { n: number; x: number; y: number; click?: boolean };

/** One step of the pointer on the screen. */
export const STEP_MS = 160;

/** The pointer's way, played one place after the other (#954). A look brings
 *  several places at once; shown as they arrive, only the last would be seen.
 *  What was already there when the view opened is not played. */
export function useZeigerweg(trail: Move[] | undefined, at?: { x: number; y: number }) {
  const [now, setNow] = useState<Move | null>(null);
  const [clicks, setClicks] = useState<Move[]>([]);
  const waiting = useRef<Move[]>([]);
  const seen = useRef<number | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);

  useEffect(() => {
    const last = trail?.length ? trail[trail.length - 1].n : 0;
    // A lower count is a browser that started anew.
    if (seen.current === null || last < seen.current) {
      seen.current = last;
      waiting.current = [];
      return;
    }
    waiting.current.push(...(trail ?? []).filter((m) => m.n > seen.current!));
    seen.current = Math.max(seen.current, last);
    const next = () => {
      const m = waiting.current.shift();
      if (!m) {
        timer.current = undefined;
        return;
      }
      setNow(m);
      if (m.click) {
        setClicks((c) => [...c.slice(-3), m]);
        setTimeout(() => setClicks((c) => c.filter((x) => x.n !== m.n)), 900);
      }
      timer.current = setTimeout(next, STEP_MS);
    };
    if (waiting.current.length && timer.current === undefined) next();
  }, [trail]);
  useEffect(() => () => clearTimeout(timer.current), []);

  return { place: now ?? at, clicks };
}
