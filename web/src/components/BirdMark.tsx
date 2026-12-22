/* The mark: seven dots, a flock in formation.
 *
 * One component, because there were three before — sidebar, setup and the
 * sign-in area each drew the same SVG themselves, and three copies of a mark
 * drift apart.
 *
 * Two cuts. `BirdMark` is the tile: white dots on flat ink, character for
 * character the same as on the website and in public/favicon.svg (radius 14
 * on 64), so the tile in the interface and the one in the browser tab are the
 * same shape. Its colours stand as literals: a tile does not change with the
 * appearance. `Marke` is the glyph alone, in currentColor, for the place
 * where the word "covey" stands beside it and both turn with light and dark.
 *
 * The name of the component is older than the mark (it used to be three
 * birds on clay); it is kept because ten files import it. */
const PUNKTE: [number, number, number][] = [
  [18.3, 64.6, 5.92],
  [35.4, 45.7, 7.06],
  [35.8, 72.5, 4.88],
  [53.7, 38.7, 6.34],
  [57.6, 58.5, 4.73],
  [63.3, 24.8, 5.99],
  [75.6, 65.9, 7.01],
];

export function BirdMark({ size = 26 }: { size?: number }) {
  return (
    <svg className="signet" aria-hidden="true" viewBox="0 0 64 64" width={size} height={size}>
      <rect width="64" height="64" rx="14" fill="#0b0b0f" />
      <svg x="9" y="9" width="46" height="46" viewBox="7 8 80 80" fill="#ffffff">
        {PUNKTE.map(([cx, cy, r]) => (
          <circle key={cx} cx={cx} cy={cy} r={r} />
        ))}
      </svg>
    </svg>
  );
}

/* The dots are a touch heavier without the tile: on their own they have to
   hold against the word beside them. */
export function Marke({ size = 22 }: { size?: number }) {
  return (
    <svg className="marke" aria-hidden="true" viewBox="7 8 80 80" width={size} height={size} fill="currentColor">
      {PUNKTE.map(([cx, cy, r]) => (
        <circle key={cx} cx={cx} cy={cy} r={r * 1.125} />
      ))}
    </svg>
  );
}
