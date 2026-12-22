/**
 * What the person typed as an address the native half can ask, or null when it is not one. `http://`
 * is added when it is missing, and anything after the path goes: the app puts its own `?since=`.
 */
export function cleanAddress(typed: string): string | null {
  const text = typed.trim();
  const match = /^(?:(https?):\/\/)?([a-z0-9.-]+)(:\d{1,5})?(\/[^\s?#]*)?$/i.exec(text.replace(/[?#].*$/, ""));
  if (!match || text === "") return null;
  const [, scheme = "http", host = "", port = "", path = "/"] = match;
  return `${scheme.toLowerCase()}://${host.toLowerCase()}${port}${path}`;
}
