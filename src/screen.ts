import type { RaceStatus } from "../modules/race";
import { ago } from "./text.ts";

/**
 * Which of the screens is shown, and what they say of the race. Pure: the native half knows how things are
 * and the app only what the person is doing.
 */
export type Screen = "link" | "linked" | "before" | "race" | "details";

export interface Shown {
  /** «Detalles» is open. */
  details: boolean;
  /** It has just been linked, and says with which race until «Seguir». */
  greeting: boolean;
}

export function screenOf(status: Pick<RaceStatus, "session" | "running">, { details, greeting }: Shown): Screen {
  if (!status.running && status.session === null) return "link";
  if (details) return "details";
  if (status.running) return "race";
  return greeting ? "linked" : "before";
}

/**
 * What a link of the QR's page does. Nothing in the middle of a race, nor with the last code that this phone
 * was linked with: it was good only once, and Android gives the same link again when the app is opened from
 * the recent ones, even after «Desenlazar».
 */
export function onLink(status: Pick<RaceStatus, "session" | "running" | "code">, code: string | null): "ignore" | "pair" | "ask" {
  if (code === null || status.running || code === status.code) return "ignore";
  return status.session === null ? "pair" : "ask";
}

/** Over this without an answer it is no longer listening. At most it asks every fifteen seconds. */
const OFFLINE_MS = 30_000;

export function raceState({ silentMs, answeredAgoMs }: Pick<RaceStatus, "silentMs" | "answeredAgoMs">): { offline: boolean; title: string; detail: string } {
  if (silentMs !== null && silentMs > OFFLINE_MS) {
    return { offline: true, title: "Sin conexión", detail: `Desde hace ${ago(silentMs)}. Te leo lo que llegue a tiempo.` };
  }
  return { offline: false, title: "Escuchando", detail: answeredAgoMs === null ? "Esperando la primera respuesta" : `Respuesta hace ${ago(answeredAgoMs)}` };
}

/** Said on «Enlazar» when it was the server who ended the link. */
export const UNLINKED = "Este móvil ya no está enlazado.";
