import { BirdMark, Marke } from "../components/BirdMark";
import Gesicht, { type Zustand } from "../components/Gesicht";

/* The shared frame of the pages that stand on their own: sign-in, sign-up,
   password reset, address confirmation, "no organisation" and the pairing
   link. One calm sheet on the page ground — the mark, one bird that greets,
   and what the page has to say. */

export { BirdMark };

export function Blatt({
  zustand = "working",
  children,
}: {
  /** What the greeting bird does: working on the way in, sleeping where
   *  there is nothing to do yet. */
  zustand?: Zustand;
  children: React.ReactNode;
}) {
  return (
    <div className="pub-sheet">
      <div className="pub-brand">
        <Marke size={22} />
        <h1>covey</h1>
      </div>
      <div className="pub-bird">
        <Gesicht schluessel="covey" zustand={zustand} groesse={76} />
      </div>
      {children}
    </div>
  );
}
