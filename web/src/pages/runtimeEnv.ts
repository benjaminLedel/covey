// The seat's sandbox environment as text and back (#858): one NAME=value per
// line, the form these variables have everywhere else somebody meets them.
// Which NAMES are allowed is the server's rule, not this file's.

export const envToText = (env: Record<string, string>) =>
  Object.keys(env)
    .sort()
    .map((k) => `${k}=${env[k]}`)
    .join("\n");

/** Returns the variables, or the 1-based number of the first line that is not
 *  an assignment. Empty lines and `#` comments are skipped. */
export function parseEnvText(text: string): Record<string, string> | number {
  const out: Record<string, string> = {};
  const lines = text.split("\n");
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (line === "" || line.startsWith("#")) continue;
    const eq = line.indexOf("=");
    if (eq <= 0) return i + 1;
    out[line.slice(0, eq).trim()] = line.slice(eq + 1).trim();
  }
  return out;
}
