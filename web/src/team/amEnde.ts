import { useCallback, useEffect, useRef, useState, type RefObject } from "react";

/** How far from the end still counts as being there. */
const NAH = 40;

/** Keeps a list of messages at its end while the reader is there (#953).
 *
 *  It follows the height of the list and not the number of entries: the typing
 *  bubble, a step of the work, a picture and a taller composer all move the end
 *  without a new entry. Somebody who has scrolled up stays where they are. */
export function useAmEnde(verlauf: RefObject<HTMLElement | null>, inhalt: RefObject<HTMLElement | null>) {
  const folgt = useRef(true);
  const [weg, setWeg] = useState(false);

  useEffect(() => {
    const el = verlauf.current;
    if (!el) return;
    let zuletzt = el.scrollTop;
    const abstand = () => el.scrollHeight - el.clientHeight - el.scrollTop;
    const nach = () => {
      // Hidden under the panel on a narrow window: nothing to measure.
      if (el.clientHeight === 0) return;
      if (folgt.current) el.scrollTop = el.scrollHeight;
      setWeg(!folgt.current && abstand() > NAH);
    };
    const gescrollt = () => {
      if (el.clientHeight === 0) return;
      /* Only a move upwards lets go. A distance alone does not say that
         somebody scrolled: the list may have grown since the last frame. */
      if (abstand() <= NAH) folgt.current = true;
      else if (el.scrollTop < zuletzt) folgt.current = false;
      zuletzt = el.scrollTop;
      setWeg(!folgt.current);
    };
    nach();
    el.addEventListener("scroll", gescrollt, { passive: true });
    const ro = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(nach);
    ro?.observe(el);
    if (inhalt.current) ro?.observe(inhalt.current);
    return () => {
      el.removeEventListener("scroll", gescrollt);
      ro?.disconnect();
    };
  }, [verlauf, inhalt]);

  /** To the end, and stay there: on a message of one's own, and by the button. */
  const ansEnde = useCallback(() => {
    folgt.current = true;
    setWeg(false);
    const el = verlauf.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [verlauf]);

  /** Before a jump to a place in the list. */
  const loslassen = useCallback(() => {
    folgt.current = false;
  }, []);

  return { weg, ansEnde, loslassen };
}
