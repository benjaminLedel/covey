/* One choice of the first-run pages: a filled card with a line and a
   sentence, optionally a bird in front. The chosen one carries an ink ring;
   there is no border otherwise. */
export function Option({
  on,
  title,
  text,
  bird,
  disabled,
  onClick,
}: {
  on: boolean;
  title: string;
  text?: string;
  bird?: React.ReactNode;
  disabled?: boolean;
  onClick: () => void;
}) {
  return (
    <button type="button" className={`ob-card${on ? " on" : ""}`} aria-pressed={on} disabled={disabled} onClick={onClick}>
      {bird}
      <span>
        <b>{title}</b>
        {text && <small>{text}</small>}
      </span>
    </button>
  );
}
