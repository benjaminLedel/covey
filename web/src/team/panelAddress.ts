/* Which tab of the panel is open stands in the address (?panel=…), so a
 * reload keeps it and a link can point to it. "akte" is the second view of the
 * activity tab. Apart from the panel itself, which is loaded only once it is
 * opened. */

const PANELS = ["profil", "aufgaben", "browser", "dateien", "gedaechtnis", "werkzeuge", "aktivitaet", "akte"] as const;
export type PanelKey = (typeof PANELS)[number];

export const panelFrom = (wert: string | null): PanelKey | null =>
  (PANELS as readonly string[]).includes(wert ?? "") ? (wert as PanelKey) : null;

/* The parameters the tab components keep in the address. They belong to the
   tab one is leaving. */
const UNTERPARAMETER = ["tab", "sub", "view", "page", "dir", "file"];

/** The address parameters with the panel on `panel`, or closed for null. */
export function mitPanel(vorher: URLSearchParams, panel: PanelKey | null): URLSearchParams {
  const n = new URLSearchParams(vorher);
  UNTERPARAMETER.forEach((p) => n.delete(p));
  if (panel) n.set("panel", panel);
  else n.delete("panel");
  return n;
}
