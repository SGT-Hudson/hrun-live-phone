/**
 * From the log that the phone writes during a test to the answer to its question. Pure: the log goes
 * in as text and the report comes out as text, so all of it can be tested on the computer.
 *
 * Durations come from `m` (time since boot) and delays from `s` (the server's time). `t`, the phone's
 * clock, may be wrong or change in the middle, and is only used when there is nothing better to show.
 */

/** A message heard later than this counts as late, and a longer silence counts as a gap. */
const LATE_MS = 15_000;
const GAP_MS = 15_000;
/** A voice that had started this long before the end of the log was heard, even if nothing says so. */
const SPEAKING_MS = 30_000;

export interface Entry {
  t: number;
  m: number;
  e: string;
  /** Like `m`, but it goes on growing if the phone is switched off and on. */
  at: number;
  [field: string]: unknown;
}

export interface MessageRow {
  id: number;
  made: number;
  receivedMs: number | null;
  startedMs: number | null;
  finishedMs: number | null;
  music: boolean;
  /** Why it was not heard, or null when it was. */
  lost: string | null;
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
  /** Somebody pressed «Terminar» with the app alive. */
  ended: boolean;
  /** Why the test ended without anybody asking, or null. */
  cut: string | null;
  /** How many times the phone closed the app, whether it brought it back or not. */
  closed: number;
  made: number;
  heard: number;
  late: number;
  missing: number;
  longestDelay: { ms: number; id: number } | null;
  longestSilence: Silence | null;
  silences: Silence[];
  /** Stretches in which the app did not run at all, because it was asleep or dead. */
  stopped: { times: number; ms: number; longestMs: number };
  battery: { from: number; to: number; perHour: number | null; mahPerHour: number | null } | null;
  screenOffMs: number;
  /** Which of the iPhone's ways of speaking (A, B, C) the test measured; null in a log from before them. */
  variant: string | null;
  messages: MessageRow[];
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
  const endsAt = clock(last.at);
  const messages = messagesOf(entries, endsAt);
  const heard = messages.filter(({ lost }) => lost === null);
  const delays = heard.map(({ id, startedMs }) => ({ id, ms: startedMs ?? 0 }));
  const silences = silencesOf(entries, (at) => clock(at) ?? first.t + at - first.at);
  const pauses = pausesOf(entries).filter((ms) => ms > GAP_MS);
  const longest = <T extends { ms: number }>(all: T[]): T | null =>
    all.reduce<T | null>((most, one) => (most && most.ms >= one.ms ? most : one), null);

  const broken = entries.find(({ e, why }) => e === "found dead" || (e === "stop" && why !== "asked"));
  const cut = broken ? (CUTS[String(broken.why)] ?? "el móvil cerró la app y no la volvió a abrir") : null;

  const summary: Summary = {
    startedAt: clock(first.at) ?? first.t,
    endedAt: endsAt ?? last.t,
    durationMs: last.at - first.at,
    ended: of("stop").some(({ why }) => why === "asked"),
    cut,
    closed: of("restart").length + (cut && !CUTS[String(broken?.why)] ? 1 : 0),
    made: messages.length,
    heard: heard.length,
    late: delays.filter(({ ms }) => ms > LATE_MS).length,
    missing: messages.length - heard.length,
    longestDelay: longest(delays),
    longestSilence: longest(silences),
    silences: silences.filter(({ ms }) => ms > GAP_MS),
    stopped: { times: pauses.length, ms: sum(pauses), longestMs: Math.max(0, ...pauses) },
    battery: batteryOf(of("bat")),
    screenOffMs: screenOffOf(entries),
    variant: variantOf(entries),
    messages,
    warnings: [],
  };
  summary.warnings = warningsOf(entries, summary, clock);
  return summary;
}

/** The ends that the app itself writes down when it cannot go on. */
const CUTS: Record<string, string> = {
  "no permission for the location": "la app no tiene permiso para usar la ubicación",
  "not allowed in the foreground": "el móvil no dejó que la app trabajara con la pantalla bloqueada",
};

/** The line in which the test is over: what the app writes when it is opened again later is not part of it. */
function endOf(entries: Entry[]): number {
  const end = entries.findIndex(({ e }) => e === "stop" || e === "found dead");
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

/**
 * Every message that the server made during the test. They come from its timetable and not from what
 * arrived: a dead app receives nothing, and its messages are precisely the ones that must count.
 */
function messagesOf(entries: Entry[], endsAt: number | null): MessageRow[] {
  const base = entries.find(({ e }) => e === "base");
  const [from, next, every] = [num(base?.last), num(base?.next), num(base?.every)];
  if (endsAt === null || from === null || next === null || every === null || every <= 0) return [];

  const rows: MessageRow[] = [];
  for (let id = from + 1, made = next; made <= endsAt; id++, made += every) {
    const own = entries.filter((entry) => entry.id === id);
    const find = (event: string) => own.find(({ e }) => e === event);
    const after = (entry: Entry | undefined) => (num(entry?.s) === null ? null : (entry?.s as number) - made);
    const started = find("say");
    const finished = find("said");
    const stillSpeaking = started && !find("sayfail") && endsAt - (num(started.s) ?? 0) < SPEAKING_MS;
    const isHeard = Boolean(finished ?? stillSpeaking);
    // The test ended before its time to be heard was over.
    if (!isHeard && !find("sayfail") && !find("drop") && endsAt - made < LATE_MS) continue;

    rows.push({
      id,
      made,
      receivedMs: after(find("msg")),
      startedMs: after(started),
      finishedMs: after(finished),
      music: started?.music === true,
      lost: isHeard ? null : lossOf(own),
    });
  }
  return rows;
}

function lossOf(own: Entry[]): string {
  const has = (event: string) => own.some(({ e }) => e === event);
  if (has("say")) return "se cortó a medias";
  if (has("sayfail")) return "llegó, pero la voz falló";
  if (has("drop")) return "llegó cuando ya había caducado";
  if (has("msg")) return "llegó y no se dijo";
  return "no llegó al móvil";
}

/** The stretches between one answer of the server and the next, the two ends of the test included. */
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
  if (inside.some(({ e }) => e === "restart")) return "el móvil cerró la app y luego la volvió a abrir";
  if (inside.some(({ e }) => e === "found dead")) return "el móvil cerró la app";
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

/** How long the app did nothing between one request and the next. Five seconds is the normal pause. */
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

/** From the line that starts the test, or else from the voice's own lines, which carry it too. */
function variantOf(entries: Entry[]): string | null {
  const of = (entry: Entry | undefined) => (typeof entry?.variant === "string" ? entry.variant : null);
  const voice = entries.find(({ e, variant }) => ["voice", "say", "said", "sayfail"].includes(e) && typeof variant === "string");
  return of(entries.find(({ e }) => e === "start")) ?? of(voice);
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

/** What may spoil the reading of the numbers above. */
function warningsOf(entries: Entry[], summary: Summary, clock: (at: number) => number | null): string[] {
  const of = (event: string) => entries.filter(({ e }) => e === event);
  const started = of("say");
  const warnings: string[] = [];
  const warn = (when: boolean, text: string) => {
    if (when) warnings.push(text);
  };

  warn(summary.cut !== null, `La prueba se cortó: ${summary.cut}.`);
  warn(
    summary.cut === null && !summary.ended,
    `El registro acaba a las ${hour(summary.endedAt)} sin que nadie pulsara «Terminar». Si ya no estaba en marcha, el móvil la cerró.`,
  );
  const exits = [...of("restart"), ...of("found dead")].map(({ exit, detail }) => exitName(num(exit), detail));
  warn(exits.length > 0, `El móvil cerró la app ${times(exits.length)}: ${exits.join("; ")}.`);

  warn(of("base").length === 0, "El servidor no contestó nunca: no se sabe cuántos mensajes hubo.");
  const silent = started.filter(({ vol }) => vol === 0).length;
  warn(silent > 0, `${count(silent, "mensaje se dijo", "mensajes se dijeron")} con el volumen a cero.`);
  const unfocused = started.filter(({ focus }) => focus === false).length;
  warn(
    unfocused > 0,
    `En ${count(unfocused, "mensaje", "mensajes")} el móvil no dejó bajar la música. Puede que no se oyeran aunque aquí cuenten: hay que fiarse del oído.`,
  );
  const voice = of("voice").findLast(({ ok }) => ok === false);
  warn(voice !== undefined, `La voz dio problemas: ${String(voice?.why)}.`);
  warn(
    of("bat").some(({ plugged }) => plugged === true),
    "El móvil estuvo enchufado parte del tiempo: así no se duerme igual, y ese rato no cuenta para la batería.",
  );
  warn(
    summary.durationMs > 0 && summary.screenOffMs < summary.durationMs * 0.8,
    `La pantalla solo estuvo apagada ${duration(summary.screenOffMs)} de ${duration(summary.durationMs)}.`,
  );
  const known = entries.find(({ s }) => num(s) !== null);
  const ahead = known ? known.t - (clock(known.at) ?? known.t) : 0;
  warn(
    Math.abs(ahead) > 60_000,
    `El reloj del móvil va ${duration(Math.abs(ahead))} ${ahead > 0 ? "adelantado" : "atrasado"}. Los retrasos no dependen de él.`,
  );
  return warnings;
}

/** The reasons of `ApplicationExitInfo` in Android that say something about this test. */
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

function verdict({ made, missing, late, cut, closed }: Summary): string {
  const result = `${count(made, "mensaje", "mensajes")}, ${missing} sin sonar y ${late} con retraso.`;
  if (cut) return `MAL: ${cut}. De ${result}`;
  if (made === 0) return "Aún no se puede decir nada: no hubo ningún mensaje.";
  if (missing > 0 || late > 0) return `MAL: de ${result}`;
  const but = closed === 0 ? "" : `, pero el móvil cerró la app ${times(closed)} y la volvió a abrir`;
  return `BIEN: ${count(made, "mensaje, dicho", "mensajes, todos dichos")} a tiempo${but}.`;
}

/** The report that is shared: the answer first, then what it comes from, and the whole log at the end. */
export function writeReport(log: string): string {
  const entries = parseLog(log);
  const summary = summarise(entries);
  if (!summary) return "No hay ningún registro que contar.\n";
  const { battery, longestDelay, longestSilence, stopped, messages } = summary;
  const phone = entries.findLast(({ e }) => e === "phone");
  const voice = entries.findLast(({ e, ok }) => e === "voice" && ok === true);
  const heard = messages.filter(({ lost }) => lost === null);
  const places = [...new Set(entries.filter(({ e }) => e === "say").map(({ out }) => PLACES[String(out)] ?? String(out)))];
  const yes = (value: unknown) => (value === true ? "sí" : "no");

  const lines = [
    "INFORME DE LA PRUEBA DE VOZ",
    "",
    verdict(summary),
    variantLine(summary.variant, phone),
    "",
    `Empezó el ${day(summary.startedAt)} a las ${hour(summary.startedAt)}, acabó a las ${hour(summary.endedAt)} y duró ${duration(summary.durationMs)}.`,
    `Pantalla apagada: ${duration(summary.screenOffMs)}.`,
    "",
    `Mensajes creados: ${summary.made}`,
    `Dichos: ${summary.heard}`,
    `  de ellos, con más de 15 s de retraso: ${summary.late}`,
    `  de ellos, con música sonando: ${heard.filter(({ music }) => music).length}`,
    `Sin sonar: ${summary.missing}`,
    `Mayor retraso: ${longestDelay ? `${inSeconds(longestDelay.ms)} (mensaje ${longestDelay.id % 1000})` : "—"}`,
    `Mayor silencio del servidor: ${longestSilence ? `${duration(longestSilence.ms)}, desde las ${hour(longestSilence.at)} (lo normal son 5 s)` : "—"}`,
    `App cerrada por el móvil: ${summary.closed === 0 ? "nunca" : times(summary.closed)}`,
    `App parada más de 15 s: ${stopped.times === 0 ? "nunca" : `${times(stopped.times)}, ${duration(stopped.ms)} en total, la más larga de ${duration(stopped.longestMs)}`}`,
    `Batería: ${battery ? `del ${battery.from} % al ${battery.to} %${battery.perHour === null ? "" : `, ${decimal(battery.perHour)} puntos por hora`}${battery.mahPerHour === null ? "" : ` (${Math.round(battery.mahPerHour)} mAh por hora)`}` : "—"}`,
    "",
    `Móvil: ${phone ? `${String(phone.model)}, ${String(phone.system)}${phone.build ? ` (${String(phone.build)})` : ""}` : "—"}`,
    ...(phone && "exempt" in phone
      ? [`Fuera del ahorro de batería: ${yes(phone.exempt)}. Procesador despierto a propósito: ${yes(phone.awake)}.`]
      : []),
    `Voz: ${voice ? `${String(voice.name)}${voice.net === true ? ", que necesita internet" : ""}` : "—"}. Por dónde sonó: ${places.join(", ") || "—"}.`,
    ...section("AVISOS", summary.warnings.map((text) => `- ${text}`)),
    ...section(
      "SILENCIOS DE MÁS DE 15 S",
      summary.silences.map(({ at, ms, why }) => `- ${hour(at)}, ${duration(ms)}: ${why}`),
    ),
    ...section("MENSAJES (lo que pasó desde que se creó cada uno)", messages.map(messageLine)),
    ...section("REGISTRO COMPLETO", [log.trimEnd()]),
    "",
  ];
  return lines.join("\n");
}

const VARIANTS: Record<string, string> = {
  A: "la voz del iPhone habla directamente",
  B: "la voz se genera aparte y suena como cualquier audio",
  C: "como B, con un silencio continuo que mantiene el audio activo",
};

function variantLine(variant: string | null, phone: Entry | undefined): string {
  if (variant === null) return "Variante de voz: —";
  const android = typeof phone?.system === "string" && phone.system.startsWith("Android");
  const what = android ? "la única que hay en Android" : VARIANTS[variant];
  return `Variante de voz: ${variant}${what ? `, ${what}` : ""}.`;
}

const PLACES: Record<string, string> = {
  bluetooth: "auriculares Bluetooth",
  wire: "auriculares con cable",
  speaker: "altavoz del móvil",
};

const section = (title: string, lines: string[]) => (lines.length === 0 ? [] : ["", title, ...lines]);

function messageLine({ id, made, receivedMs, startedMs, finishedMs, music, lost }: MessageRow): string {
  const start = `- ${id % 1000}, creado a las ${hour(made)}:`;
  if (lost !== null) return `${start} NO SONÓ, ${lost}${receivedMs === null ? "" : ` (llegó a los ${inSeconds(receivedMs)})`}`;
  const late = startedMs !== null && startedMs > LATE_MS ? "  << TARDE" : "";
  return `${start} llegó ${inSeconds(receivedMs)}, empezó ${inSeconds(startedMs)}, acabó ${inSeconds(finishedMs)}, ${music ? "con" : "sin"} música${late}`;
}
