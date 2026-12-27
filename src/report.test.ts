import assert from "node:assert/strict";
import { test } from "node:test";

import { duration, parseLog, summarise, summaryOf, writeReport } from "./report.ts";

process.env.TZ = "Europe/Madrid";

const SECOND = 1000;
const MINUTE = 60 * SECOND;
/** 8:30 in Madrid. */
const START = Date.UTC(2027, 2, 14, 7, 30);

type Fields = Record<string, unknown>;

const ONEPLUS: Fields = { model: "OnePlus X", system: "Android 16", build: "B1", app: "0.9.0", exempt: true, awake: false };
const IPHONE: Fields = { model: "Apple iPhone", system: "iOS 27.2", app: "0.9.0", saver: false };

/** Writes a log like the phone's. `at` is in ms since the start, and `skew` how wrong its clock is. */
class Phone {
  private written: { at: number; line: string }[] = [];
  skew = 0;
  boot = 7_000_000;

  write(at: number, e: string, fields: Fields = {}) {
    this.written.push({ at, line: JSON.stringify({ t: START + at + this.skew, m: this.boot + at, e, ...fields }) });
    return this;
  }

  /** In the order in which they happened: the tests write the voice and the requests apart. */
  get log(): string {
    return this.written.toSorted((one, other) => one.at - other.at).map(({ line }) => line).join("\n");
  }

  start(phone: Fields = ONEPLUS, variant = "A") {
    return this.write(0, "start", { variant }).write(1, "phone", phone).write(10, "voice", { ok: true, name: "es-es-x", net: false, variant })
      .write(100, "base", { last: 100, every: 5, s: START + 100 }).write(150, "screen", { is: "off" }).ok(100);
  }

  ok(at: number) {
    return this.write(at, "req", { ok: true, ms: 80, s: START + at });
  }

  fail(at: number, why = "SocketTimeoutException") {
    return this.write(at, "req", { ok: false, ms: 4900, why });
  }

  /** An answer every so often, without the two ends. */
  quiet(from: number, to: number, every = 5 * SECOND) {
    for (let at = from + every; at < to; at += every) this.ok(at);
    return this;
  }

  /** A message made at `made`, that arrives two seconds later and is said at once. */
  said(id: number, made: number, late = 2 * SECOND, fields: Fields = {}) {
    return this.write(made + 2 * SECOND, "msg", { id, p: 2, k: "km", made: START + made, s: START + made + 2 * SECOND })
      .write(made + late, "say", { id, what: "message", s: START + made + late, music: true, focus: true, vol: 60, out: "bluetooth", variant: "A", ...fields })
      .write(made + late + 5 * SECOND, "said", { id, what: "message", s: START + made + late + 5 * SECOND })
      .write(made + late + 5 * SECOND, "done", { id, state: 1, lag: late });
  }

  unsaid(id: number, made: number, state: number, p = 0) {
    return this.write(made, "msg", { id, p, made: START + made, s: START + made }).write(made + SECOND, "done", { id, state });
  }

  stop(at: number, why = "asked") {
    return this.write(at, "stop", { why, s: START + at });
  }

  summary() {
    const summary = summarise(parseLog(this.log));
    assert.ok(summary);
    return summary;
  }
}

test("a good race: every message with how late it began", () => {
  const phone = new Phone().start().quiet(0, 10 * MINUTE).said(101, MINUTE).said(102, 3 * MINUTE, 4 * SECOND).said(103, 6 * MINUTE, 20 * SECOND)
    .write(MINUTE, "bat", { pct: 90, plugged: false, mah: 4000 }).write(9 * MINUTE, "bat", { pct: 88, plugged: false, mah: 3900 }).stop(10 * MINUTE);
  const { messages, late, ended, cut, closed, silences, screenOffMs } = phone.summary();
  assert.deepEqual(messages.map(({ id, fate, startedMs, finishedMs }) => [id, fate, startedMs, finishedMs]), [
    [101, "said", 2000, 7000], [102, "said", 4000, 9000], [103, "said", 20_000, 25_000],
  ]);
  assert.deepEqual(late, { median: 4000, p90: 20_000, most: 20_000, over: 1 });
  assert.deepEqual([ended, cut, closed, silences.length], [true, null, 0, 0]);
  assert.equal(screenOffMs, 10 * MINUTE - 150);

  const report = writeReport(phone.log, "Carrera de ejemplo");
  assert.match(report, /^INFORME DE HRUN LIVE · VOZ\nCarrera de ejemplo\n\n3 de 3 mensajes dichos, 1 con más de 15 s de retraso\.\n/);
  assert.match(report, /- 101 \(automático, km\), creado a las 08:31:00: llegó 2 s, empezó 2 s, acabó 7 s, con música\n/);
  assert.match(report, /103 .*<< TARDE/);
  assert.match(report, /Batería: del 90 % al 88 %/);
  assert.doesNotMatch(report, /AVISOS|Manera de hablar/);
  assert.match(summaryOf(report), /con música  << TARDE$/);
});

test("what was not said is told apart", () => {
  const phone = new Phone().start().quiet(0, 5 * MINUTE).said(101, MINUTE).unsaid(102, 2 * MINUTE, 2, 2).unsaid(103, 2 * MINUTE, 4).unsaid(104, 3 * MINUTE, 3)
    .write(4 * MINUTE, "msg", { id: 105, p: 1, made: START + 4 * MINUTE, s: START + 4 * MINUTE }).stop(5 * MINUTE);
  assert.deepEqual(phone.summary().messages.map(({ fate, who }) => [fate, who]), [
    ["said", "automático, km"], ["dropped", "automático"], ["muted", "copiloto"], ["failed", "copiloto"], ["lost", "alguien espera"],
  ]);
  const report = writeReport(phone.log);
  assert.match(report, /1 de 5 mensajes dichos\. OJO: 2 sin decir por un fallo\./);
  assert.match(report, /caducados o sustituidos por otro más nuevo: 1\n  en silencio \(a petición o por el altavoz\): 1\n  la voz falló: 1\n  sin saber qué fue de ellos: 1/);
});

test("a repeat is not a second message, nor changes how late the first was", () => {
  const phone = new Phone().start().quiet(0, 5 * MINUTE).said(101, MINUTE)
    .write(3 * MINUTE, "say", { id: 101, what: "repeat", s: START + 3 * MINUTE }).write(3 * MINUTE + 5000, "said", { id: 101, what: "repeat", s: START + 3 * MINUTE + 5000 })
    .stop(5 * MINUTE);
  assert.deepEqual(phone.summary().messages.map(({ startedMs, finishedMs }) => [startedMs, finishedMs]), [[2000, 7000]]);
});

test("the voice cheers are told apart from the messages", () => {
  const phone = new Phone().start().quiet(0, 10 * MINUTE).said(101, MINUTE);
  const cheer = (id: number, at: number, ms = 6000) => phone.write(at + SECOND, "cheer", { cheer: id, made: START + at, ms, s: START + at + SECOND });
  cheer(7, MINUTE).write(MINUTE + 2 * SECOND, "sound", { cheer: 7, ok: false, why: "HTTP 503" }).write(MINUTE + 6 * SECOND, "sound", { cheer: 7, ok: true, ms: 300, bytes: 40_000 })
    .write(MINUTE + 8 * SECOND, "say", { cheer: 7, what: "cheer", s: START + MINUTE + 8 * SECOND, music: true, focus: true, vol: 60, out: "bluetooth" })
    .write(MINUTE + 10 * SECOND, "play", { cheer: 7, what: "cheer", s: START + MINUTE + 10 * SECOND }).write(MINUTE + 16 * SECOND, "done", { cheer: 7, state: 1, lag: 10_000 });
  cheer(101, 2 * MINUTE).write(2 * MINUTE + 9 * SECOND, "playfail", { cheer: 101, why: "no headphones", started: true }).write(2 * MINUTE + 9 * SECOND, "done", { cheer: 101, state: 3 });
  cheer(9, 3 * MINUTE).stop(10 * MINUTE);
  assert.deepEqual(phone.summary().messages.map(({ id, fate, startedMs }) => [id, fate, startedMs]), [[101, "said", 2000]]);
  assert.deepEqual(phone.summary().cheers.map(({ id, fate, broughtMs, startedMs, why }) => [id, fate, broughtMs, startedMs, why]), [
    [7, "said", 6000, 10_000, ["HTTP 503"]], [101, "failed", null, null, ["no headphones"]], [9, "lost", null, null, []],
  ]);
  const report = writeReport(phone.log);
  assert.match(report, /1 de 1 mensaje dicho\.\n/);
  assert.match(report, /Ánimos de voz: 1 de 3 sonaron\n/);
  assert.match(report, /- 7 \(6 s\), grabado a las 08:31:00: bajado 6 s, sonó 10 s \(HTTP 503\)\n/);
  assert.match(report, /- 9 \(6 s\), .*: sin bajar, no sonó: lo quitaron, o la carrera acabó antes\n/);
  assert.doesNotMatch(writeReport(new Phone().start().quiet(0, MINUTE).stop(MINUTE).log), /ánimo/i);
});

test("a cheer that gave way to somebody at 50 m is told by when it sounded whole", () => {
  const at = (seconds: number) => MINUTE + seconds * SECOND;
  const phone = new Phone().start().quiet(0, 3 * MINUTE).write(at(1), "cheer", { cheer: 7, made: START + MINUTE, ms: 15_000, s: START + at(1) })
    .write(at(2), "sound", { cheer: 7, ok: true, ms: 300, bytes: 40_000 }).write(at(5), "play", { cheer: 7, s: START + at(5) })
    .write(at(8), "playfail", { cheer: 7, why: "somebody at 50 m", started: true }).write(at(30), "play", { cheer: 7, s: START + at(30) })
    .write(at(45), "played", { cheer: 7, ms: 15_000, s: START + at(45) }).write(at(45), "done", { cheer: 7, state: 1 }).stop(3 * MINUTE);
  assert.match(writeReport(phone.log), /- 7 \(15 s\), grabado a las 08:31:00: bajado 2 s, sonó 30 s \(somebody at 50 m\)\n/);
});

test("a phone that closes the app and brings it back", () => {
  const phone = new Phone().start().quiet(0, 2 * MINUTE).write(4 * MINUTE, "restart", { exit: 3, detail: "" }).quiet(4 * MINUTE, 6 * MINUTE).stop(6 * MINUTE);
  const { closed, silences, stopped, ended } = phone.summary();
  assert.deepEqual([closed, ended, stopped.times], [1, true, 1]);
  assert.equal(silences[0]?.why, "el móvil cerró la app y luego la recuperó");
  assert.match(writeReport(phone.log), /El móvil cerró la app 1 vez: faltaba memoria\./);
});

test("one that stays closed until he opens it", () => {
  const phone = new Phone().start().quiet(0, 2 * MINUTE).write(9 * MINUTE, "found dead", { exit: 10 }).write(9 * MINUTE + 50, "restart", { exit: 10 })
    .quiet(9 * MINUTE, 12 * MINUTE).stop(12 * MINUTE);
  assert.equal(phone.summary().closed, 1);
  assert.equal(phone.summary().silences[0]?.why, "el móvil cerró la app, hasta que se volvió a abrir");
});

test("without coverage it says since when, and the fifteen seconds outside the race are not a silence", () => {
  const phone = new Phone().start().quiet(0, 2 * MINUTE, 15 * SECOND);
  for (let at = 2 * MINUTE; at < 5 * MINUTE; at += 5 * SECOND) phone.fail(at, "UnknownHostException");
  phone.write(2 * MINUTE, "net", { is: "none" }).quiet(5 * MINUTE, 8 * MINUTE, 15 * SECOND).stop(8 * MINUTE);
  const { silences } = phone.summary();
  assert.equal(silences.length, 1);
  assert.match(silences[0]?.why ?? "", /^el servidor no contestó \(36 intentos, sin red: UnknownHostException\)$/);
});

test("an end that nobody asked for says why", () => {
  assert.match(writeReport(new Phone().start().quiet(0, MINUTE).stop(MINUTE, "unlinked").log), /- Se paró sola: este móvil dejó de estar enlazado\./);
  assert.match(writeReport(new Phone().start().quiet(0, MINUTE).stop(MINUTE, "over").log), /la carrera ya se había cerrado/);
  assert.match(writeReport(new Phone().start().quiet(0, MINUTE).log), /sin que nadie pulsara «Terminar»/);
});

test("the iPhone's ways of speaking, also when it changed in the middle", () => {
  const phone = new Phone().start(IPHONE, "A").quiet(0, 2 * MINUTE).said(101, MINUTE, 2000, { variant: "B" }).stop(2 * MINUTE);
  assert.match(writeReport(phone.log), /Manera de hablar: A, B\./);
});

test("a wrong clock on the phone is told, and changes no delay", () => {
  const phone = new Phone();
  phone.skew = 3 * MINUTE;
  phone.start().quiet(0, 2 * MINUTE).said(101, MINUTE).stop(2 * MINUTE);
  assert.equal(phone.summary().messages[0]?.startedMs, 2000);
  assert.match(writeReport(phone.log), /El reloj del móvil va 3 min 0 s adelantado/);
});

test("a log with nothing, or cut in the middle of a line, is not an error", () => {
  assert.equal(writeReport(""), "No hay ningún registro que contar.\n");
  assert.match(writeReport(`${new Phone().start().log}\n{"t":1,"m"`), /No llegó ningún mensaje/);
});

test("durations", () => {
  assert.deepEqual([400, 59_000, 61_000, 3_660_000].map(duration), ["0 s", "59 s", "1 min 1 s", "1 h 1 min"]);
});
