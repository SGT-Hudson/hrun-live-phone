/** The race that the phone is linked to, as the server describes it. */
export interface Session {
  label: string;
  runner: string | null;
  startAt: number | null;
}

/** From the server's answer or from what the native half keeps of it; null when it is not one. */
export function readSession(raw: unknown): Session | null {
  if (typeof raw === "string") {
    try {
      return readSession(JSON.parse(raw));
    } catch {
      return null;
    }
  }
  if (typeof raw !== "object" || raw === null) return null;
  const { label, runner, start_at } = raw as Record<string, unknown>;
  if (typeof label !== "string") return null;
  return { label, runner: typeof runner === "string" ? runner : null, startAt: typeof start_at === "number" ? start_at : null };
}

/** «Carrera de ejemplo · Nombre» */
export const nameOf = ({ label, runner }: Session): string => (runner === null ? label : `${label} · ${runner}`);
