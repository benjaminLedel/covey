import { BirdMark } from "../components/BirdMark";
import Gesicht, { type Zustand } from "../components/Gesicht";

/* The shared frame of the pages that stand on their own: sign-in, sign-up,
   password reset, address confirmation, "no organisation" and the pairing
   link. No card: the page itself is the sheet — the flock that greets, a large
   line, and what the page has to say. */

export { BirdMark };

/* The flock that greets, as the 2027 draft draws it: four birds of different
   size and mood, standing shoulder to shoulder. */
const TRUPP: { wer: string; zustand: Zustand; groesse: number }[] = [
  // The keys are chosen for their plumage (Gesicht hashes the key): coral,
  // green, blue and yellow, the four the draft shows.
  { wer: "gruss-runa-3", zustand: "sleeping", groesse: 54 },
  { wer: "gruss-egon-6", zustand: "working", groesse: 76 },
  { wer: "gruss-ada-2", zustand: "waiting", groesse: 90 },
  { wer: "gruss-mira-6", zustand: "thinking", groesse: 68 },
];

/* The same four, wide awake and a size larger: the page that asks how much
   somebody wants to see (the first sign-in) is theirs alone. */
const TRUPP_WACH: typeof TRUPP = [
  { wer: "gruss-runa-3", zustand: "working", groesse: 60 },
  { wer: "gruss-egon-6", zustand: "thinking", groesse: 84 },
  { wer: "gruss-ada-2", zustand: "waiting", groesse: 100 },
  { wer: "gruss-mira-6", zustand: "working", groesse: 76 },
];

export function Trupp({
  zustand,
  wach = false,
}: {
  /** Set where the page has one thing to say about its own state (a link
   *  being checked, nothing to do yet): then the tallest bird shows it. */
  zustand?: Zustand;
  /** The awake, larger flock of the first-run page. */
  wach?: boolean;
}) {
  return (
    <div className="pub-trupp" aria-hidden="true">
      {(wach ? TRUPP_WACH : TRUPP).map((v, i) => (
        <Gesicht key={v.wer} schluessel={v.wer} zustand={i === 2 && zustand ? zustand : v.zustand} groesse={v.groesse} />
      ))}
    </div>
  );
}

export function Blatt({
  zustand,
  children,
}: {
  zustand?: Zustand;
  children: React.ReactNode;
}) {
  return (
    <div className="pub-sheet">
      <Trupp zustand={zustand} />
      {children}
    </div>
  );
}
