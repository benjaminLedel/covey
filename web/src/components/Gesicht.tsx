import { useId, useMemo } from "react";
import { BUILDS, FACINGS, PLUMAGES, lookOf, useLook, type Look } from "../look";
/* The stylesheet travels with the component: the signed-out pages show a bird
   without loading app.css. */
import "./gesicht.css";

/* An agent's face: a bird from the flock.
 *
 * A roster of monograms looks like a table, and a workforce that looks like
 * a table gets treated as one. This product says agents are employees; then
 * one should be able to tell them apart without reading the name.
 *
 * Nobody has to maintain one: the bird is computed from the agent's slug, so
 * the same agent has the same bird on every device and in every session. Who
 * wants another picks plumage, build and direction in the profile (#888); that
 * choice is stored with the agent and stands above the slug.
 *
 * It also shows the state the list otherwise carries only as a word, and each
 * state moves differently, so a glance tells them apart (gesicht.css, `.pip`):
 *
 *   working   — shuffles and hops now and then, looks around, blinks
 *   waiting   — waves a wing: it is asking somebody
 *   thinking  — sways and looks up, three dots rise beside it
 *   sleeping  — eyes closed, breathes deeply, two z drift away
 *   killed    — stands still, desaturated, with the no-entry sign
 *
 * The birds are the only colour in the interface: the chrome around them
 * stays monochrome, and a place that belongs to an agent takes its tint from
 * the plumage (`federfarbe`).
 *
 * Everything stands still once the operating system asks for less motion.
 */

export type Zustand = "working" | "waiting" | "thinking" | "sleeping" | "killed";

/* Eight plumages — main, shade, light. Fixed, not rolled from the hash: a
   freely computed colour lands on neon yellow sooner or later, and then the
   eye stands on nothing. The same eight as on the website. */
const GEFIEDER = [
  ["#ffd862", "#eba22f", "#fff1aa"],
  ["#87c6ff", "#458ddd", "#c4e6ff"],
  ["#b2d889", "#6fa565", "#e3efaf"],
  ["#c5adfa", "#9279dc", "#e2d4ff"],
  ["#ff9978", "#e36346", "#ffd2aa"],
  ["#ffb4c6", "#e68297", "#ffe4dc"],
  ["#8edaca", "#55a29e", "#cff3e1"],
  ["#ffb367", "#de8040", "#ffe2bc"],
] as const;

/* Four builds: body outline, tuft, breast feathers and the height the face
   sits at. With eight plumages and two directions that is 64 birds from one
   blueprint; two agents that still share one differ by name. */
const KOERPER = [
  "M10 58C10 35 25 15 51 15S90 37 90 60C90 80 74 89 49 89S10 79 10 58Z",
  "M14 59C14 40 27 9 50 9C74 9 87 41 87 61C87 81 72 89 49 89S14 79 14 59Z",
  "M7 62C7 38 24 22 49 22C73 22 93 41 93 63C93 82 75 89 50 89S7 80 7 62Z",
  "M16 65Q13 13 51 13C75 13 86 31 86 62Q86 89 51 89Q17 89 16 65Z",
];
const SCHOPF = [
  "M48 18Q41 1 36 7Q33 12 48 18M49 18Q53 2 58 7Q62 12 49 18",
  "M48 12Q42 1 37 4Q33 8 48 12",
  "M46 25Q32 17 36 12Q41 8 46 25M49 25Q45 7 53 9Q58 12 49 25",
  "M47 16Q51 2 58 5Q61 10 47 16",
];
const BRUST = [
  "M41 69l3 3m5-5 3 4m5-4 2 3m5-2 1 1M48 77l2 1m5-2 2 2",
  "M43 69q3 4 6 0m3-2q3 5 6 0m3 1q2 3 4 0",
  "M41 72l2-2m6 3 1-3m6 3 2-3m5 1 2-2",
  "M44 68l2 4m5-5 2 4m5-4 2 4",
];
const AUGENHOEHE = [43, 39, 49, 42];

/* A small, stable hash over the slug. No randomness: the same agent gets the
   same bird, always. */
function hash(text: string): number {
  let h = 2166136261;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return Math.abs(h);
}

/** The whole look: what was chosen, and the slug's for the rest. A name this
 *  version does not know counts as not chosen. */
export function vollerLook(schluessel: string, look?: Look) {
  const h = hash(schluessel);
  return {
    plumage: PLUMAGES.find((p) => p === look?.plumage) ?? PLUMAGES[h % 8],
    build: BUILDS.find((b) => b === look?.build) ?? BUILDS[Math.floor(h / 8) % 4],
    facing: FACINGS.find((f) => f === look?.facing) ?? FACINGS[Math.floor(h / 32) % 2],
  };
}

/** The main colour of a plumage by its name. */
export const gefiederfarbe = (name: (typeof PLUMAGES)[number]): string => GEFIEDER[PLUMAGES.indexOf(name)][0];

/* Each trait comes from a different place in the hash, or two of them would
   move in step. */
function bauplan(schluessel: string, look?: Look) {
  const h = hash(schluessel);
  const l = vollerLook(schluessel, look);
  return {
    gefieder: GEFIEDER[PLUMAGES.indexOf(l.plumage)],
    form: BUILDS.indexOf(l.build),
    gespiegelt: l.facing === "left",
    /* So that the flock does not blink in step. */
    takt: (h % 9) * 0.6 + 0.5,
  };
}

/** The main colour of an agent's plumage — what tints a place that is its. */
export function federfarbe(schluessel: string): string {
  return bauplan(schluessel, lookOf(schluessel)).gefieder[0];
}

export default function Gesicht({
  schluessel,
  zustand = "working",
  groesse = 26,
  look,
}: {
  /** The agent's slug — the bird is computed from it. */
  schluessel: string;
  zustand?: Zustand;
  groesse?: number;
  /** A look that is not the agent's stored one: while one is being chosen. */
  look?: Look;
}) {
  const id = useId();
  const eigener = useLook(schluessel);
  const g = useMemo(() => bauplan(schluessel, look ?? eigener), [schluessel, look, eigener]);
  const [haupt, schatten, licht] = g.gefieder;
  const zu = zustand === "sleeping" || zustand === "killed";
  const y = AUGENHOEHE[g.form] + (zu ? 6 : 0);

  return (
    <svg
      className={`pip gesicht z-${zustand}`}
      style={{ ["--delay" as string]: `-${g.takt}s` }}
      width={groesse}
      height={groesse}
      viewBox="0 0 100 100"
      aria-hidden="true"
    >
      <defs>
        <radialGradient id={id} cx=".37" cy=".29" r=".77">
          <stop stopColor={licht} stopOpacity=".85" />
          <stop offset=".39" stopColor={haupt} />
          <stop offset="1" stopColor={schatten} />
        </radialGradient>
      </defs>
      {/* The bird in a group of its own: a stopped one is greyed, and its
          stop sign below must stay red (#414). */}
      <g className="pip-teile" transform={g.gespiegelt ? "translate(100 0) scale(-1 1)" : undefined}>
        <g className="hop">
          <path d="M40 85l-1 10h-3m24-10 2 10h4" fill="none" stroke="#49372b" strokeLinecap="round" strokeWidth="3.4" />
          <g className="plume">
            <path className="tuft" fill={haupt} d={SCHOPF[g.form]} />
            <path fill={haupt} d={KOERPER[g.form]} />
            <path fill={`url(#${id})`} opacity=".56" d={KOERPER[g.form]} />
            <path className="wing" fill={schatten} d="M28 54C23 48 10 55 6 68Q5 73 13 72Q23 70 28 54" />
            <path className="tip" fill={schatten} d="M78 53Q89 49 95 69Q96 74 89 71Q79 67 78 53" />
            <g transform={`translate(0 ${y})`} fill="#211e1a">
              {zu ? (
                <path d="M37 1q4 5 8 0m17 0q4 5 8 0" fill="none" stroke="#26231d" strokeWidth="2.7" strokeLinecap="round" />
              ) : (
                /* Two groups, on purpose: the outer carries the glance set
                   from outside, the inner the bird's own looking around.
                   Both on one group would let the animation overwrite the
                   glance every second. */
                <g className="gesicht-blick">
                  <g className="look">
                    <g className="blink">
                      <ellipse cx="41" rx="3.3" ry="5.6" />
                      <ellipse cx="66" rx="3.3" ry="5.6" />
                    </g>
                  </g>
                </g>
              )}
              <path className="jaw" fill="#f98331" stroke="#cc5e25" strokeWidth=".8" d="M47 6Q54 -1 60 6L54 11Q53 12 47 6Z" />
              <path fill="#ffa541" d="M47 6Q54 -1 60 6Z" />
              <ellipse fill="#ef754a" opacity=".38" cx="33" cy="8" rx="5" ry="2.6" />
              <ellipse fill="#ef754a" opacity=".38" cx="73" cy="8" rx="5" ry="2.6" />
            </g>
            <path d={BRUST[g.form]} fill="none" stroke={licht} opacity=".72" strokeWidth="2.7" strokeLinecap="round" />
          </g>
        </g>
      </g>
      {zustand === "sleeping" && (
        <g className="snore" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
          <path d="M76 24h6l-6 7h6" />
          <path d="M85 9h8l-8 9h8" />
        </g>
      )}
      {zustand === "thinking" && (
        <g className="ponder" fill="currentColor">
          <circle cx="80" cy="21" r="2" />
          <circle cx="86" cy="14" r="3" />
          <circle cx="94" cy="7" r="4" />
        </g>
      )}
      {/* Stopped (#414): the sign everybody reads as "no entry", on the
          corner. A stopped colleague cannot be written to. */}
      {zustand === "killed" && (
        <g className="pip-stopp">
          <circle cx="82" cy="82" r="16" />
          <rect x="72.5" y="79" width="19" height="6" rx="1.5" />
        </g>
      )}
    </svg>
  );
}
