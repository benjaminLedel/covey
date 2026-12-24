import { useEffect, useState } from "react";
import { Link } from "react-router";
import { NavIcon } from "./navicons";

export type MenuItem = {
  icon: string;
  label: string;
  onClick?: () => void;
  /** A page of the app. */
  to?: string;
  state?: unknown;
  /** A file to fetch, under this name. */
  href?: string;
  download?: string;
  /** A choice that is on. */
  on?: boolean;
  danger?: boolean;
};

/* A button that opens a short menu under it: what would otherwise stand as a
 * row of words. Escape and a click beside it close it. */
export function MenuButton({
  icon,
  label,
  items,
  className,
  wrap = "menu-ort",
  disabled,
  tip,
  tour,
}: {
  icon: string;
  label: string;
  items: MenuItem[];
  className: string;
  wrap?: string;
  disabled?: boolean;
  /** Shows the label as the conversation's head does; otherwise as a title. */
  tip?: boolean;
  tour?: string;
}) {
  const [open, setOpen] = useState(false);
  useEffect(() => {
    if (!open) return;
    const key = (e: KeyboardEvent) => e.key === "Escape" && setOpen(false);
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [open]);
  const close = () => setOpen(false);
  return (
    <div className={wrap}>
      <button
        type="button"
        className={`${className}${open ? " an" : ""}`}
        disabled={disabled}
        onClick={() => setOpen((v) => !v)}
        aria-label={label}
        aria-expanded={open}
        aria-haspopup="menu"
        data-tour={tour}
        data-tip={tip && !open ? label : undefined}
        title={tip ? undefined : label}
      >
        <NavIcon name={icon} />
      </button>
      {open && (
        <>
          <div className="foot-menu-backdrop" onClick={close} />
          <div className="foot-menu" role="menu">
            {items.map((a, i) => {
              const inside = (
                <>
                  <NavIcon name={a.icon} />
                  <span>{a.label}</span>
                </>
              );
              return (
                <span key={a.label} style={{ display: "contents" }}>
                  {a.danger && i > 0 && <div className="sep" />}
                  {a.to ? (
                    <Link to={a.to} state={a.state} role="menuitem" className="tm-menue-link" onClick={close}>
                      {inside}
                    </Link>
                  ) : a.href ? (
                    <a href={a.href} download={a.download} role="menuitem" className="tm-menue-link" onClick={close}>
                      {inside}
                    </a>
                  ) : (
                    <button
                      type="button"
                      role="menuitem"
                      className={a.danger ? "danger" : a.on ? "on" : undefined}
                      onClick={() => {
                        close();
                        a.onClick?.();
                      }}
                    >
                      {inside}
                    </button>
                  )}
                </span>
              );
            })}
          </div>
        </>
      )}
    </div>
  );
}
