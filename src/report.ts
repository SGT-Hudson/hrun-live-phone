/**
 * From the log that the phone writes during a race to a report that somebody can read. Pure: the log goes
 * in as text and the report comes out as text, so all of it can be tested on the computer.
 *
 * Durations come from `m` (time since boot) and delays from `s` (the server's time). `t`, the phone's
 * clock, may be wrong or change in the middle, and is only used when there is nothing better to show.
 * The log carries neither the messages' words nor the phone's key: only their numbers.
 */

/** A message heard later than this counts as late. */
const LATE_MS = 15_000;
/** A longer silence counts as a gap: at most, the phone asks every fifteen seconds. */
const GAP_MS = 25_000;

export interface Entry {
  t: number;
  m: number;
  e: string;
  /** Like `m`, but it goes on growing if the phone is switched off and on. */
  at: number;
  [field: string]: unknown;
}

/** What became of a message, as the server is told (`race-rules.cases.json`). */
export type Fate = "said" | "dropped" | "failed" | "muted" | "lost";

export interface MessageRow {
  id: number;
  made: number;
  /** From when it was made to each thing, or null when it did not happen. */
  receivedMs: number | null;
  startedMs: number | null;
  finishedMs: number | null;
  who: string;
  music: boolean;
  fate: Fate;
}

/** A voice cheer: `said` when its recording sounded. One that is `lost` waited until the end, or was taken away. */
export interface CheerRow {
  id: number;
  made: number;
  lengthMs: number;
  /** From when it was recorded to each thing, or null when it did not happen. */
  broughtMs: number | null;
  startedMs: number | null;
  fate: Fate;
  /** What went wrong with it, once each. */
  why: string[];
}

export interface Silence {
  at: number;
  ms: number;
  why: string;
}

export interface Summary {
  startedAt: number;
  endedAt: number;
  durationMs: number;
  /** He pressed «Terminar». */
  ended: boolean;
  /** Why the race ended without anybody asking, or null. */
  cut: string | null;
  /** How many times the phone closed the app. */
  closed: number;
  messages: MessageRow[];
  cheers: CheerRow[];
  /** How late the ones that were said began to sound. */
  late: { median: number; p90: number; most: number; over: number } | null;
  longestSilence: Silence | null;
  silences: Silence[];
  /** Stretches in which the app did not run at all, because it was asleep or dead. */
  stopped: { times: number; ms: number; longestMs: number };
  battery: { from: number; to: number; perHour: number | null; mahPerHour: number | null } | null;
  screenOffMs: number;
  /** The iPhone's ways of speaking (A, B, C) that were used, in order. */
  variants: string[];
  warnings: string[];
}

const num = (value: unknown): number | null => (typeof value === "number" && Number.isFinite(value) ? value : null);
const sum = (values: number[]): number => values.reduce((total, value) => total + value, 0);

/** The lines that can be read, in order. A crash may leave one cut short, and that one is skipped. */
export function parseLog(text: string): Entry[] {
  const entries: Entry[] = [];
  for (const line of text.split("\n")) {
    if (line.trim() === "") continue;
    let raw: unknown;
    try {
      raw = JSON.parse(line);
    } catch {
      continue;
    }
    const entry = raw as Entry;
    if (typeof entry !== "object" || entry === null) continue;
    if (num(entry.t) === null || num(entry.m) === null || typeof entry.e !== "string") continue;

    const before = entries.at(-1);
    // Less time since boot than in the line before: the phone was switched off, and only its clock
    // can say for how long.
    const step = !before ? entry.m : entry.m >= before.m ? entry.m - before.m : Math.max(0, entry.t - before.t);
    entries.push({ ...entry, at: (before?.at ?? 0) + step });
  }
  return entries;
}

export function summarise(entries: Entry[]): Summary | null {
  entries = entries.slice(0, endOf(entries) + 1);
  const first = entries[0];
  const last = entries.at(-1);
  if (!first || !last) return null;

  const of = (event: string) => entries.filter(({ e }) => e === event);
  const clock = serverClock(entries);
  const messages = messagesOf(entries);
  const silences = silencesOf(entries, (at) => clock(at) ?? first.t + at - first.at);
  const pauses = pausesOf(entries).filter((ms) => ms > GAP_MS);
  const stop = of("stop")[0];

  const summary: Summary = {
    startedAt: clock(first.at) ?? first.t,
    endedAt: clock(last.at) ?? last.t,
    durationMs: last.at - first.at,
    ended: String(stop?.why).startsWith("asked"),
    cut: CUTS[String(stop?.why)] ?? null,
    // The phone brought it back by itself, or he did by opening it: that one says both things.
    closed: of("restart").length,
    messages,
    cheers: cheersOf(entries, clock),
    late: lateOf(messages),
    longestSilence: silences.reduce<Silence | null>((most, one) => (most && most.ms >= one.ms ? most : one), null),
    silences: silences.filter(({ ms }) => ms > GAP_MS),
    stopped: { times: pauses.length, ms: sum(pauses), longestMs: Math.max(0, ...pauses) },
    battery: batteryOf(of("bat")),
    screenOffMs: screenOffOf(entries),
    variants: [...new Set(entries.flatMap(({ variant }) => (typeof variant === "string" ? [variant] : [])))],
    warnings: [],
  };
  summary.warnings = warningsOf(entries, summary, clock);
  return summary;
}

/** The ends that nobody asked for. */
const CUTS: Record<string, string> = {
  unlinked: "este móvil dejó de estar enlazado",
  over: "la carrera ya se había cerrado",
  "no key": "el móvil no pudo leer su clave",
};

/** The line in which the race is over. */
function endOf(entries: Entry[]): number {
  const end = entries.findIndex(({ e }) => e === "stop");
  return end < 0 ? entries.length - 1 : end;
}

/** The server's time at a moment of the log, from the nearest line before it that knew it. */
function serverClock(entries: Entry[]): (at: number) => number | null {
  const known = entries.flatMap(({ at, s }) => (num(s) === null ? [] : [{ at, s: s as number }]));
  return (at) => {
    const point = known.findLast((one) => one.at <= at) ?? known[0];
    return point ? point.s + at - point.at : null;
  };
}

const FATES: Record<number, Fate> = { 1: "said", 2: "dropped", 3: "failed", 4: "muted" };
const WHO: Record<number, string> = { 0: "copiloto", 1: "alguien espera", 2: "automático" };

/** Every message that reached the phone, in order. What never reached it only the server knows. */
function messagesOf(entries: Entry[]): MessageRow[] {
  return entries.filter(({ e }) => e === "msg").flatMap((arrived) => {
    const [id, made] = [num(arrived.id), num(arrived.made)];
    if (id === null || made === null) return [];
    const own = entries.filter((entry) => entry.id === id && entry.what !== "repeat");
    const after = (event: string) => {
      const s = num(own.findLast(({ e }) => e === event)?.s);
      return s === null ? null : Math.max(0, s - made);
    };
    return [{
      id,
      made,
      receivedMs: after("msg"),
      startedMs: after("say"),
      finishedMs: after("said"),
      who: [WHO[num(arrived.p) ?? -1], arrived.k].filter((word) => typeof word === "string").join(", "),
      music: own.some(({ e, music }) => e === "say" && music === true),
      fate: FATES[num(own.find(({ e }) => e === "done")?.state) ?? -1] ?? "lost",
    }];
  });
}

/** Every cheer that the server offered, in order. */
function cheersOf(entries: Entry[], clock: (at: number) => number | null): CheerRow[] {
  const ids = [...new Set(entries.flatMap(({ e, cheer }) => (e === "cheer" && num(cheer) !== null ? [cheer as number] : [])))];
  return ids.map((id) => {
    // A race that the phone cut in two has it twice.
    const own = entries.filter(({ cheer }) => cheer === id);
    const made = num(own.find(({ e }) => e === "cheer")?.made) ?? 0;
    const after = (entry: Entry | undefined) => {
      const at = entry && (num(entry.s) ?? clock(entry.at));
      return at == null ? null : Math.max(0, at - made);
    };
    return {
      id,
      made,
      lengthMs: num(own.find(({ e }) => e === "cheer")?.ms) ?? 0,
      broughtMs: after(own.find(({ e, ok }) => e === "sound" && ok === true)),
      // The last time: one that gave way to somebody at 50 m sounded whole later.
      startedMs: after(own.findLast(({ e }) => e === "play")),
      fate: FATES[num(own.find(({ e }) => e === "done")?.state) ?? -1] ?? "lost",
      why: [...new Set(own.flatMap(({ e, ok, why }) => ((e === "sound" && ok === false) || e === "playfail" || e === "sayfail" ? [String(why)] : [])))],
    };
  });
}

function lateOf(messages: MessageRow[]): Summary["late"] {
  const all = messages.flatMap(({ fate, startedMs }) => (fate === "said" && startedMs !== null ? [startedMs] : [])).sort((one, other) => one - other);
  if (all.length === 0) return null;
  const at = (share: number) => all[Math.min(all.length - 1, Math.ceil(all.length * share) - 1)] as number;
  return { median: at(0.5), p90: at(0.9), most: all.at(-1) as number, over: all.filter((ms) => ms > LATE_MS).length };
}

/** The stretches between one answer of the server and the next, the two ends of the race included. */
function silencesOf(entries: Entry[], hourOf: (at: number) => number): Silence[] {
  const silences: Silence[] = [];
  let start = 0;
  entries.forEach((to, index) => {
    const from = entries[start] as Entry;
    const answered = to.e === "req" && to.ok === true;
    if (index === 0 || (!answered && index < entries.length - 1)) return;
    const ms = to.at - from.at;
    silences.push({ at: hourOf(from.at), ms, why: silenceReason(entries.slice(start, index + 1), ms) });
    start = index;
  });
  return silences;
}

function silenceReason(inside: Entry[], ms: number): string {
  if (inside.some(({ e }) => e === "found dead")) return "el móvil cerró la app, hasta que se volvió a abrir";
  if (inside.some(({ e }) => e === "restart")) return "el móvil cerró la app y luego la recuperó";
  const failed = inside.filter(({ e, ok }) => e === "req" && ok === false);
  const still = sum(pausesOf(inside).filter((pause) => pause > GAP_MS));
  if (still >= ms / 2) {
    const asleep = sum(inside.filter(({ e }) => e === "asleep").map(({ cpu }) => num(cpu) ?? 0));
    return asleep >= still / 2 ? "el móvil se durmió" : "el móvil tuvo parada la app";
  }
  const kinds = [...new Set(failed.map(({ why }) => String(why)))].join(", ");
  const offline = inside.some(({ e, is }) => e === "net" && is === "none") ? ", sin red" : "";
  return `el servidor no contestó (${failed.length} intentos${offline}${kinds ? `: ${kinds}` : ""})`;
}

/** How long the app did nothing between one request and the next. */
function pausesOf(entries: Entry[]): number[] {
  const turns = entries.filter(({ e }, index) => e === "req" || index === 0 || index === entries.length - 1);
  return turns.slice(1).map((turn, index) => {
    const took = turn.e === "req" ? (num(turn.ms) ?? 0) : 0;
    return turn.at - took - (turns[index] as Entry).at;
  });
}

/** Only the stretches without a charger count for the speed at which it goes down. */
function batteryOf(readings: Entry[]): Summary["battery"] {
  const [first, last] = [readings[0], readings.at(-1)];
  const [from, to] = [num(first?.pct), num(last?.pct)];
  if (from === null || to === null) return null;
  let [ms, pct, mah] = [0, 0, 0];
  let knowsMah = true;
  readings.slice(1).forEach((reading, index) => {
    const before = readings[index] as Entry;
    if (reading.plugged === true || before.plugged === true) return;
    ms += reading.at - before.at;
    pct += (num(before.pct) ?? 0) - (num(reading.pct) ?? 0);
    const [had, has] = [num(before.mah), num(reading.mah)];
    if (had === null || has === null) knowsMah = false;
    else mah += had - has;
  });
  const hours = ms / 3_600_000;
  // Under ten minutes a single point of battery would already look like six per hour.
  const enough = hours >= 1 / 6;
  return { from, to, perHour: enough ? pct / hours : null, mahPerHour: enough && knowsMah ? mah / hours : null };
}

function screenOffOf(entries: Entry[]): number {
  let total = 0;
  let since: number | null = null;
  for (const { e, is, at } of entries) {
    if (e !== "screen") continue;
    if (is === "off") since ??= at;
    else if (since !== null) {
      total += at - since;
      since = null;
    }
  }
  return total + (since === null ? 0 : (entries.at(-1)?.at ?? since) - since);
}

/** What went wrong, or may spoil the reading of the numbers above. */
function warningsOf(entries: Entry[], summary: Summary, clock: (at: number) => number | null): string[] {
  const of = (event: string) => entries.filter(({ e }) => e === event);
  const started = of("say");
  const warnings: string[] = [];
  const warn = (when: boolean, text: string) => {
    if (when) warnings.push(text);
  };

  warn(summary.cut !== null, `Se paró sola: ${summary.cut}.`);
  warn(summary.cut === null && !summary.ended, `El registro acaba a las ${hour(summary.endedAt)} sin que nadie pulsara «Terminar». Si ya no estaba en marcha, el móvil la cerró.`);
  const exits = of("restart").map(({ exit, detail }) => exitName(num(exit), detail));
  warn(exits.length > 0, `El móvil cerró la app ${times(exits.length)}: ${exits.join("; ")}.`);
  warn(of("cut").length > 0, "El móvil no dejó que la app volviera con la pantalla bloqueada.");
  warn(of("base").length === 0 && of("restart").length === 0, "El servidor no contestó nunca.");

  const silent = started.filter(({ vol }) => vol === 0).length;
  warn(silent > 0, `${count(silent, "frase se dijo", "frases se dijeron")} con el volumen a cero.`);
  const unfocused = started.filter(({ focus }) => focus === false).length;
  warn(unfocused > 0, `En ${count(unfocused, "frase", "frases")} el móvil no dejó bajar la música. Puede que no se oyeran aunque aquí cuenten.`);
  const voice = of("voice").findLast(({ ok }) => ok === false);
  warn(voice !== undefined, `La voz dio problemas: ${String(voice?.why)}.`);
  const failures = [...new Set(of("sayfail").map(({ why }) => String(why)))];
  warn(failures.length > 0, `La voz falló al decir algo: ${failures.join(", ")}.`);
  warn(of("location").some(({ is }) => is === "denied"), "La app no tenía permiso para usar la ubicación, que es lo que la mantiene despierta.");
  warn(of("bat").some(({ plugged }) => plugged === true), "El móvil estuvo enchufado parte del tiempo: ese rato no cuenta para la batería.");
  const known = entries.find(({ s }) => num(s) !== null);
  const ahead = known ? known.t - (clock(known.at) ?? known.t) : 0;
  warn(Math.abs(ahead) > 60_000, `El reloj del móvil va ${duration(Math.abs(ahead))} ${ahead > 0 ? "adelantado" : "atrasado"}. Los retrasos no dependen de él.`);
  return warnings;
}

/** The reasons of `ApplicationExitInfo` in Android that say something here. */
const EXITS: Record<number, string> = {
  1: "se cerró ella sola",
  2: "el sistema la mató",
  3: "faltaba memoria",
  4: "falló",
  5: "falló",
  6: "no respondía",
  9: "gastaba demasiado",
  10: "la cerró la persona o un ajuste del móvil",
  11: "alguien la detuvo desde los ajustes",
  13: "la cerró el sistema",
  14: "estaba congelada y el sistema la mató",
};

function exitName(reason: number | null, detail: unknown): string {
  const name = reason === null ? "sin motivo conocido" : (EXITS[reason] ?? `motivo ${reason}`);
  return typeof detail === "string" && detail !== "" ? `${name} (${detail})` : name;
}

// --- the text ---

const two = (value: number) => String(value).padStart(2, "0");
const times = (value: number) => count(value, "vez", "veces");
const count = (value: number, one: string, many: string) => `${value} ${value === 1 ? one : many}`;
const decimal = (value: number) => value.toFixed(1).replace(".", ",");
const inSeconds = (ms: number | null) => (ms === null ? "—" : `${Math.max(0, Math.round(ms / 1000))} s`);

function hour(ms: number): string {
  const date = new Date(ms);
  return `${two(date.getHours())}:${two(date.getMinutes())}:${two(date.getSeconds())}`;
}

function day(ms: number): string {
  const date = new Date(ms);
  return `${date.getDate()}/${date.getMonth() + 1}/${date.getFullYear()}`;
}

export function duration(ms: number): string {
  const seconds = Math.round(ms / 1000);
  if (seconds < 60) return `${seconds} s`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes} min ${seconds % 60} s`;
  return `${Math.floor(minutes / 60)} h ${minutes % 60} min`;
}

const fated = (messages: MessageRow[], fate: Fate) => messages.filter((one) => one.fate === fate).length;

function verdict({ messages, late }: Summary): string {
  if (messages.length === 0) return "No llegó ningún mensaje.";
  const [said, failed, lost] = [fated(messages, "said"), fated(messages, "failed"), fated(messages, "lost")];
  const result = `${said} de ${count(messages.length, "mensaje dicho", "mensajes dichos")}${late && late.over > 0 ? `, ${late.over} con más de 15 s de retraso` : ""}`;
  return failed + lost === 0 ? `${result}.` : `${result}. OJO: ${failed + lost} sin decir por un fallo.`;
}

/** The report that is shared: the answer first, then what it comes from, and the whole log at the end. */
export function writeReport(log: string, race: string | null = null): string {
  const entries = parseLog(log);
  const summary = summarise(entries);
  if (!summary) return "No hay ningún registro que contar.\n";
  const { battery, late, longestSilence, stopped, messages, cheers } = summary;
  const phone = entries.findLast(({ e }) => e === "phone");
  const voice = entries.findLast(({ e, ok }) => e === "voice" && ok === true);
  const places = [...new Set(entries.filter(({ e }) => e === "say").map(({ out }) => PLACES[String(out)] ?? String(out)))];
  const yes = (value: unknown) => (value === true ? "sí" : "no");

  const lines = [
    "INFORME DE HRUN LIVE · VOZ",
    ...(race === null ? [] : [race]),
    "",
    verdict(summary),
    "",
    `Empezó el ${day(summary.startedAt)} a las ${hour(summary.startedAt)}, acabó a las ${hour(summary.endedAt)} y duró ${duration(summary.durationMs)}.`,
    `Pantalla apagada: ${duration(summary.screenOffMs)}.`,
    "",
    `Mensajes que llegaron: ${messages.length}`,
    `  dichos: ${fated(messages, "said")}`,
    `  caducados o sustituidos por otro más nuevo: ${fated(messages, "dropped")}`,
    `  en silencio (a petición o por el altavoz): ${fated(messages, "muted")}`,
    `  la voz falló: ${fated(messages, "failed")}`,
    ...(fated(messages, "lost") > 0 ? [`  sin saber qué fue de ellos: ${fated(messages, "lost")}`] : []),
    `Retraso al empezar a sonar: ${late ? `${inSeconds(late.median)} lo normal, ${inSeconds(late.p90)} nueve de cada diez, ${inSeconds(late.most)} el que más` : "—"}`,
    ...(cheers.length === 0 ? [] : [`Ánimos de voz: ${cheers.filter(({ fate }) => fate === "said").length} de ${cheers.length} sonaron`]),
    `Mayor silencio del servidor: ${longestSilence ? `${duration(longestSilence.ms)}, desde las ${hour(longestSilence.at)}` : "—"}`,
    `App cerrada por el móvil: ${summary.closed === 0 ? "nunca" : times(summary.closed)}`,
    `App parada más de 25 s: ${stopped.times === 0 ? "nunca" : `${times(stopped.times)}, ${duration(stopped.ms)} en total, la más larga de ${duration(stopped.longestMs)}`}`,
    `Batería: ${battery ? `del ${battery.from} % al ${battery.to} %${battery.perHour === null ? "" : `, ${decimal(battery.perHour)} puntos por hora`}${battery.mahPerHour === null ? "" : ` (${Math.round(battery.mahPerHour)} mAh por hora)`}` : "—"}`,
    "",
    `Móvil: ${phone ? `${String(phone.model)}, ${String(phone.system)}${phone.build ? ` (${String(phone.build)})` : ""}, app ${String(phone.app)}` : "—"}`,
    ...(phone && "exempt" in phone ? [`Fuera del ahorro de batería: ${yes(phone.exempt)}. Procesador despierto a propósito: ${yes(phone.awake)}.`] : []),
    `Voz: ${voice ? `${String(voice.name)}${voice.net === true ? ", que necesita internet" : ""}` : "—"}. Por dónde sonó: ${places.join(", ") || "—"}.`,
    ...(isAndroid(phone) ? [] : [`Manera de hablar: ${summary.variants.join(", ") || "—"}.`]),
    ...section("AVISOS", summary.warnings.map((text) => `- ${text}`)),
    ...section("SILENCIOS DE MÁS DE 25 S", summary.silences.map(({ at, ms, why }) => `- ${hour(at)}, ${duration(ms)}: ${why}`)),
    ...section("MENSAJES (lo que pasó desde que se creó cada uno)", messages.map(messageLine)),
    ...section("ÁNIMOS DE VOZ (lo que pasó desde que se grabó cada uno)", cheers.map(cheerLine)),
    ...section("REGISTRO COMPLETO", [log.trimEnd()]),
    "",
  ];
  return lines.join("\n");
}

const isAndroid = (phone: Entry | undefined) => typeof phone?.system === "string" && phone.system.startsWith("Android");

const PLACES: Record<string, string> = {
  bluetooth: "auriculares Bluetooth",
  wire: "auriculares con cable",
  speaker: "altavoz del móvil",
};

const section = (title: string, lines: string[]) => (lines.length === 0 ? [] : ["", title, ...lines]);

const UNSAID: Record<Exclude<Fate, "said">, string> = {
  dropped: "no se dijo: caducó o llegó otro más nuevo",
  muted: "no se dijo: en silencio o sin auriculares",
  failed: "LA VOZ FALLÓ",
  lost: "NO SE SABE",
};

function messageLine({ id, made, receivedMs, startedMs, finishedMs, music, who, fate }: MessageRow): string {
  const start = `- ${id} (${who}), creado a las ${hour(made)}: llegó ${inSeconds(receivedMs)}`;
  if (fate !== "said") return `${start}, ${UNSAID[fate]}`;
  const late = startedMs !== null && startedMs > LATE_MS ? "  << TARDE" : "";
  return `${start}, empezó ${inSeconds(startedMs)}, acabó ${inSeconds(finishedMs)}, ${music ? "con" : "sin"} música${late}`;
}

const UNHEARD: Record<Exclude<Fate, "said">, string> = {
  dropped: "no llegó a tiempo",
  muted: "en silencio hasta el final",
  failed: "NO SE PUDO OÍR",
  lost: "no sonó: lo quitaron, o la carrera acabó antes",
};

function cheerLine({ id, made, lengthMs, broughtMs, startedMs, fate, why }: CheerRow): string {
  const brought = broughtMs === null ? "sin bajar" : `bajado ${inSeconds(broughtMs)}`;
  const end = fate === "said" ? `sonó ${inSeconds(startedMs)}` : UNHEARD[fate];
  return `- ${id} (${inSeconds(lengthMs)}), grabado a las ${hour(made)}: ${brought}, ${end}${why.length > 0 ? ` (${why.join(", ")})` : ""}`;
}

/** What of the report fits on the phone's own screen: all but the log. */
export const summaryOf = (report: string): string => report.split("\nREGISTRO COMPLETO\n")[0]!.trimEnd();
