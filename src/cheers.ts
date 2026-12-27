import type { TestCheer } from "../modules/race";
import { hour } from "./text.ts";

/** A test cheer in «Antes de salir»: what it says of itself, and what its button does. */
export interface CheerLine {
  id: number;
  title: string;
  text: string;
  wrong: boolean;
  /** Null while its sound is on the way. */
  button: "play" | "stop" | null;
}

/** More than these would push «Empezar» off the screen. */
export const FEW = 3;

/** The newest first: whoever is testing now is looking at it. */
export const cheerLines = (cheers: readonly TestCheer[]): CheerLine[] =>
  [...cheers]
    .sort((one, other) => other.id - one.id)
    .map(({ id, who, ms, made, heard, is }) => ({
      id,
      title: `Ánimo de prueba de ${who}`,
      text:
        is === "playing"
          ? "Sonando…"
          : is === "failed"
            ? "No se ha podido oír: prueba otra vez"
            : `${length(ms)} · ${is === "coming" ? "bajando…" : heard ? "ya ha sonado" : `grabado a las ${hour(made)}`}`,
      wrong: is === "failed",
      button: is === "coming" ? null : is === "playing" ? "stop" : "play",
    }));

/** «0:06». The longest there is lasts 15 seconds. */
const length = (ms: number) => `0:${String(Math.max(1, Math.floor(ms / 1000))).padStart(2, "0")}`;
