import type { RaceChecks, RaceStatus } from "../modules/race";

/** The rows of «Antes de salir»: how each thing is and, if needed, the one thing to do about it. */
export type Action = "voice" | "heard" | "location" | "settings" | "notices" | "exemption";

export interface Row {
  title: string;
  /** Fine, something to look at, or something still to do. */
  is: "ok" | "warn" | "todo";
  text: string;
  action?: { does: Action; label: string };
}

const LOW_BATTERY = 80;
const LOW_VOLUME = 30;

/** @param heard what he answered to «¿La has oído…?»; null while he has not. */
export function checklist(status: Pick<RaceStatus, "answers" | "battery">, checks: RaceChecks, heard: boolean | null): Row[] {
  const { output, outputName, music, volume, saver, location, notices, exempt } = checks;
  const rows: (Row | null)[] = [
    output === "speaker"
      ? { title: "Auriculares", is: "warn", text: "Sale por el altavoz: conecta tus auriculares" }
      : { title: "Auriculares", is: "ok", text: `${outputName ?? "Auriculares"} conectados` },
    music ? { title: "Música", is: "ok", text: "Está sonando" } : { title: "Música", is: "todo", text: "Pon la tuya en tu app de siempre" },
    voice(checks, heard),
    connection(status.answers),
    battery(status.battery, checks.plugged),
    { title: "Ahorro de batería", ...(saver ? { is: "warn", text: "Encendido: apágalo en los ajustes" } : { is: "ok", text: "Apagado" }) },
    location === null ? null : place(location),
    notices === null
      ? null
      : notices
        ? { title: "Notificaciones", is: "ok", text: "Permitidas" }
        : { title: "Notificaciones", is: "warn", text: "Sin permiso: no verías que sigue escuchando", action: { does: "notices", label: "Permitir" } },
    exempt === null
      ? null
      : exempt
        ? { title: "Permiso de batería", is: "ok", text: "Puede seguir con la pantalla bloqueada" }
        : { title: "Permiso de batería", is: "warn", text: "Sin él, el móvil puede cerrar la app en carrera", action: { does: "exemption", label: "Permitir" } },
    volume !== null && volume < LOW_VOLUME ? { title: "Volumen", is: "warn", text: `Al ${volume} %: súbelo` } : null,
  ];
  return rows.filter((row) => row !== null);
}

function voice({ trial }: RaceChecks, heard: boolean | null): Row {
  const again = { does: "voice", label: "Probar" } as const;
  if (trial === "speaking") return { title: "Voz", is: "todo", text: "Sonando…" };
  if (trial === "failed") return { title: "Voz", is: "warn", text: "No suena: mira en los ajustes que el móvil tenga voz en español", action: again };
  if (trial === null) return { title: "Voz", is: "todo", text: "¿La oyes sobre la música?", action: again };
  if (heard === null) return { title: "Voz", is: "todo", text: "¿La has oído y la música ha vuelto?", action: { does: "heard", label: "Sí" } };
  return heard ? { title: "Voz", is: "ok", text: "La oyes bien", action: again } : { title: "Voz", is: "warn", text: "Sube el volumen y prueba otra vez", action: again };
}

function connection(answers: boolean | null): Row {
  if (answers === null) return { title: "Conexión", is: "todo", text: "Preguntando al servidor…" };
  return answers ? { title: "Conexión", is: "ok", text: "El servidor responde" } : { title: "Conexión", is: "warn", text: "Sin conexión: prueba en un momento" };
}

function battery(percent: number | null, plugged: boolean): Row {
  if (percent === null) return { title: "Batería", is: "todo", text: "El móvil no lo dice" };
  if (percent >= LOW_BATTERY) return { title: "Batería", is: "ok", text: `${percent} %` };
  return plugged ? { title: "Batería", is: "todo", text: `${percent} %, cargando` } : { title: "Batería", is: "warn", text: `${percent} %: cárgalo antes de salir` };
}

function place(location: "granted" | "denied" | "ask"): Row {
  const why = "Solo para que la app siga despierta. No se envía ni se guarda.";
  if (location === "granted") return { title: "Ubicación", is: "ok", text: why };
  if (location === "ask") return { title: "Ubicación", is: "todo", text: why, action: { does: "location", label: "Permitir" } };
  return { title: "Ubicación", is: "warn", text: "Sin permiso, el móvil dormirá la app al bloquearlo", action: { does: "settings", label: "Ajustes" } };
}
