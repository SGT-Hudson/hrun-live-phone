/** The code that the copilot's page shows: eight characters, as `K7QM-4TXP`. */
export const CODE_LENGTH = 8;

/**
 * What somebody types or pastes, as the server reads it (`cleanPhoneCode` in the web): any case, spaces and
 * dashes wherever, an O for a 0 and an I or an L for a 1.
 */
export const cleanCode = (typed: string): string =>
  typed
    .toUpperCase()
    .replace(/O/g, "0")
    .replace(/[IL]/g, "1")
    .replace(/[^0-9A-Z]/g, "")
    .slice(0, CODE_LENGTH);

export const showCode = (code: string): string => `${code.slice(0, 4)}-${code.slice(4)}`;

/** The code inside the link of the QR's page, `hrunlive://pair?c=K7QM4TXP`; null for any other link. */
export function codeOfLink(link: string | null): string | null {
  const found = /^hrunlive:\/\/pair\/?\?(?:.*&)?c=([^&#]*)/i.exec(link ?? "");
  const raw = found?.[1] ?? "";
  const code = cleanCode(raw);
  return code.length === CODE_LENGTH && raw.length <= CODE_LENGTH + 1 ? code : null;
}
