import { readSession } from "./session.ts";

export type Paired = { key: string; session: string } | { error: keyof typeof PAIR_ERRORS };

/** The texts of the screen «Enlazar» when it does not work. */
export const PAIR_ERRORS = {
  code: "Ese código no existe o ha caducado: pide otro.",
  offline: "Sin conexión: prueba en un momento.",
  many: "Demasiados intentos. Espera un minuto y vuelve a probar.",
} as const;

const TIMEOUT_MS = 10_000;

interface Phone {
  platform: string;
  app: string;
  os: string;
}

/**
 * Exchanges the code for this phone's key. Only the server's own «no such code» is one: any other answer
 * (a hotel's page, a server being updated) is a matter of trying again.
 */
export async function pair(address: string, code: string, phone: Phone, ask: typeof fetch = fetch): Promise<Paired> {
  const stop = new AbortController();
  const timer = setTimeout(() => stop.abort(), TIMEOUT_MS);
  try {
    const response = await ask(`${address}/api/phone/pair`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ code, ...phone }),
      signal: stop.signal,
    });
    // The firewall's, before the web: its body is not ours.
    if (response.status === 429) return { error: "many" };
    const answer: unknown = await response.json();
    if (typeof answer !== "object" || answer === null) return { error: "offline" };
    const { key, session, error } = answer as Record<string, unknown>;
    if (response.status === 404 && error === "code") return { error: "code" };
    if (response.status !== 200 || typeof key !== "string" || readSession(session) === null) return { error: "offline" };
    return { key, session: JSON.stringify(session) };
  } catch {
    return { error: "offline" };
  } finally {
    clearTimeout(timer);
  }
}
