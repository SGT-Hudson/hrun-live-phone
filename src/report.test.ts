import assert from "node:assert/strict";
import { test } from "node:test";

import { duration, parseLog, summarise, writeReport } from "./report.ts";

process.env.TZ = "Europe/Madrid";

const SECOND = 1000;
const MINUTE = 60 * SECOND;
const EVERY = 5 * MINUTE;
/** 10:00 in Madrid, in the middle of a test that makes message 101 at 10:05. */
const TEN = Date.UTC(2026, 11, 16, 9, 0);

type Fields = Record<string, unknown>;

const ONEPLUS: Fields = { model: "OnePlus X", system: "Android 16", build: "B1", exempt: true, awake: false };
const IPHONE: Fields = { model: "Apple iPhone", system: "iOS 26.2", saver: false };

/** Writes a log like the phone's. `at` is in ms since the start, and `skew` how wrong its clock is. */
class Phone {
  private written: { at: number; line: string }[] = [];
  skew = 0;
  boot = 7_000_000;

  write(at: number, e: string, fields: Fields = {}) {
    this.written.push({ at, line: JSON.stringify({ t: TEN + at + this.skew, m: this.boot + at, e, ...fields }) });
    return this;
  }

  /** In the order in which they happened: the tests write the voice and the requests apart. */
  get lines(): string[] {
    return this.written.toSorted((one, other) => one.at - other.at).map(({ line }) => line);
  }

  /** Without a variant, like the logs from before there were three ways of speaking. */
  start(variant?: string, phone: Fields = ONEPLUS) {
    const own = variant === undefined ? {} : { variant };
    return this.write(0, "start", own)
      .write(1, "phone", phone)
      .write(10, "voice", { ok: true, name: "es-es-x", net: false, ...own })
      .write(100, "base", { last: 100, next: TEN + EVERY, every: EVERY, s: TEN + 100 })
      .write(150, "screen", { is: "off" })
      .ok(100);
  }

  ok(at: number) {
    return this.write(at, "req", { ok: true, ms: 80, last: 100 + Math.floor(at / EVERY), s: TEN + at });
  }

  fail(at: number, why = "SocketTimeoutException") {
    return this.write(at, "req", { ok: false, ms: 4900, why });
  }

  /** An answer every five seconds, without the two ends. */
  quiet(from: number, to: number) {
    for (let at = from + 5 * SECOND; at < to; at += 5 * SECOND) this.ok(at);
    return this;
  }

  received(id: number, at: number) {
    return this.write(at, "msg", { id, made: TEN + (id - 100) * EVERY, s: TEN + at });
  }

  said(id: number, at: number, fields: Fields = {}) {
    return this.write(at, "say", { id, s: TEN + at, music: true, focus: true, vol: 60, out: "bluetooth", ...fields })
      .write(at + 5 * SECOND, "said", { id, s: TEN + at + 5 * SECOND });
  }

  stop(at: number) {
    return this.write(at, "stop", { why: "asked", s: TEN + at });
  }

  summary() {
    const summary = summarise(parseLog(this.lines.join("\n")));
    assert.ok(summary);
    return summary;
  }

  report() {
    return writeReport(this.lines.join("\n"));
  }
}

/** Twelve minutes with messages 101 and 102, both heard three seconds after being made. */
function goodTest() {
  return new Phone()
    .start()
    .quiet(0, EVERY + 2 * SECOND)
    .ok(EVERY + 2 * SECOND)
    .received(101, EVERY + 2 * SECOND)
    .said(101, EVERY + 3 * SECOND)
    .quiet(EVERY + 2 * SECOND, 2 * EVERY + 2 * SECOND)
    .ok(2 * EVERY + 2 * SECOND)
    .received(102, 2 * EVERY + 2 * SECOND)
    .said(102, 2 * EVERY + 3 * SECOND)
    .quiet(2 * EVERY + 2 * SECOND, 12 * MINUTE)
    .stop(12 * MINUTE);
}

test("a test in which everything sounds on time", () => {
  const summary = goodTest().summary();
  assert.equal(summary.made, 2);
  assert.equal(summary.heard, 2);
  assert.equal(summary.late, 0);
  assert.equal(summary.missing, 0);
  assert.deepEqual(summary.longestDelay, { ms: 3 * SECOND, id: 101 });
  assert.equal(summary.longestSilence?.ms, 5 * SECOND);
  assert.deepEqual(summary.silences, []);
  assert.deepEqual(summary.stopped, { times: 0, ms: 0, longestMs: 0 });
  assert.equal(summary.ended, true);
  assert.deepEqual(summary.warnings, []);
  assert.match(goodTest().report(), /BIEN: 2 mensajes, todos dichos a tiempo\./);
});

test("sixteen seconds is late and fifteen is not", () => {
  const heardAfter = (ms: number) =>
    new Phone().start().quiet(0, EVERY + ms).received(101, EVERY + ms).said(101, EVERY + ms)
      .quiet(EVERY + ms, 7 * MINUTE).stop(7 * MINUTE).summary();
  assert.equal(heardAfter(15 * SECOND).late, 0);
  assert.equal(heardAfter(16 * SECOND).late, 1);
  assert.equal(heardAfter(16 * SECOND).heard, 1);
  assert.equal(heardAfter(16 * SECOND).longestDelay?.ms, 16 * SECOND);
});

test("messages that were made while the app was dead count as missing", () => {
  const phone = new Phone().start().quiet(0, 3 * MINUTE).write(3 * EVERY + MINUTE, "found dead", { exit: 10, detail: "stop" });
  // Opening the app again hours later adds a line that is no longer part of the test.
  phone.write(90 * MINUTE, "found dead", { exit: 10, detail: "stop" });
  const summary = phone.summary();
  assert.equal(summary.made, 3);
  assert.equal(summary.missing, 3);
  assert.deepEqual(summary.messages.map(({ lost }) => lost), Array(3).fill("no llegó al móvil"));
  assert.equal(summary.ended, false);
  assert.equal(summary.silences.length, 1);
  assert.equal(summary.silences[0]?.why, "el móvil cerró la app");
  assert.equal(summary.stopped.times, 1);
  assert.match(summary.warnings.join("\n"), /La prueba se cortó/);
  assert.match(summary.warnings.join("\n"), /cerró la app 1 vez: la cerró la persona o un ajuste del móvil \(stop\)/);
  assert.match(phone.report(), /MAL: el móvil cerró la app y no la volvió a abrir\. De 3 mensajes, 3 sin sonar y 0 con retraso\./);
});

test("a test that the phone cut short is not a good one, even if no message was lost", () => {
  const phone = new Phone().start().quiet(0, EVERY).received(101, EVERY + SECOND).said(101, EVERY + SECOND)
    .quiet(EVERY, EVERY + 20 * SECOND).write(EVERY + 24 * SECOND, "found dead", { exit: 10 });
  assert.equal(phone.summary().missing, 0);
  const report = phone.report();
  assert.match(report, /\nMAL: el móvil cerró la app y no la volvió a abrir\. De 1 mensaje, 0 sin sonar y 0 con retraso\./);
  assert.match(report, /App cerrada por el móvil: 1 vez\n/);
});

test("a test that the app could not go on with says why, and nobody closed it", () => {
  const phone = new Phone().start().write(MINUTE, "stop", { why: "no permission for the location" });
  assert.match(phone.report(), /\nMAL: la app no tiene permiso para usar la ubicación\. De 0 mensajes/);
  assert.equal(phone.summary().closed, 0);
});

test("a test that the phone closed and opened again says so next to the good news", () => {
  const phone = new Phone().start().quiet(0, EVERY).received(101, EVERY + SECOND).said(101, EVERY + SECOND)
    .write(EVERY + 10 * SECOND, "restart", { exit: 3 }).quiet(EVERY + 10 * SECOND, 6 * MINUTE).stop(6 * MINUTE);
  assert.match(phone.report(), /BIEN: 1 mensaje, dicho a tiempo, pero el móvil cerró la app 1 vez y la volvió a abrir\./);
  assert.match(goodTest().report(), /App cerrada por el móvil: nunca\n/);
});

test("each message that was not heard says why", () => {
  const summary = new Phone()
    .start()
    .ok(EVERY)
    .received(101, EVERY + 3 * MINUTE)
    .write(EVERY + 3 * MINUTE, "drop", { id: 101, why: "expired" })
    .received(102, 2 * EVERY + SECOND)
    .write(2 * EVERY + 2 * SECOND, "sayfail", { id: 102, why: "engine error -4", again: false })
    .received(103, 3 * EVERY + SECOND)
    .write(3 * EVERY + 2 * SECOND, "say", { id: 103, s: TEN + 3 * EVERY + 2 * SECOND })
    .write(3 * EVERY + 3 * SECOND, "sayfail", { id: 103, why: "stopped", again: false })
    .received(104, 4 * EVERY + SECOND)
    .stop(5 * EVERY + MINUTE)
    .summary();
  assert.deepEqual(summary.messages.map(({ lost }) => lost), [
    "llegó cuando ya había caducado",
    "llegó, pero la voz falló",
    "se cortó a medias",
    "llegó y no se dijo",
    "no llegó al móvil",
  ]);
});

test("a second attempt that works counts as heard", () => {
  const summary = new Phone()
    .start()
    .received(101, EVERY + SECOND)
    .write(EVERY + 2 * SECOND, "sayfail", { id: 101, why: "the engine is gone", again: true })
    .said(101, EVERY + 5 * SECOND)
    .stop(6 * MINUTE)
    .summary();
  assert.equal(summary.heard, 1);
});

test("a message made just before the end is not asked for, and one being spoken is heard", () => {
  assert.equal(new Phone().start().quiet(0, EVERY + 4 * SECOND).stop(EVERY + 4 * SECOND).summary().made, 0);
  assert.equal(new Phone().start().quiet(0, EVERY + 20 * SECOND).stop(EVERY + 20 * SECOND).summary().missing, 1);
  const speaking = new Phone()
    .start()
    .received(101, EVERY + SECOND)
    .write(EVERY + 2 * SECOND, "say", { id: 101, s: TEN + EVERY + 2 * SECOND })
    .stop(EVERY + 4 * SECOND)
    .summary();
  assert.equal(speaking.heard, 1);
});

test("the causes of a silence are told apart", () => {
  const withoutServer = new Phone().start();
  for (let at = 5 * SECOND; at < MINUTE; at += 5 * SECOND) withoutServer.fail(at);
  withoutServer.ok(MINUTE).stop(MINUTE + SECOND);
  const network = withoutServer.summary();
  assert.equal(network.silences.length, 1);
  assert.equal(network.silences[0]?.why, "el servidor no contestó (11 intentos: SocketTimeoutException)");
  assert.equal(network.stopped.times, 0);

  const nap = (cpu: number) =>
    new Phone().start().write(4 * MINUTE, "asleep", { ms: 4 * MINUTE, cpu }).ok(4 * MINUTE + 100).stop(4 * MINUTE + SECOND).summary();
  assert.equal(nap(4 * MINUTE).silences[0]?.why, "el móvil se durmió");
  assert.equal(nap(0).silences[0]?.why, "el móvil tuvo parada la app");
  assert.equal(nap(0).stopped.times, 1);
  assert.ok(nap(0).stopped.ms >= 239 * SECOND);

  const back = new Phone().start().write(2 * MINUTE, "restart", { exit: 3 }).ok(2 * MINUTE + 50).stop(2 * MINUTE + SECOND).summary();
  assert.equal(back.silences[0]?.why, "el móvil cerró la app y luego la volvió a abrir");
  assert.match(back.warnings.join("\n"), /cerró la app 1 vez: faltaba memoria/);
});

test("a wrong phone clock, or one that changes in the middle, moves nothing", () => {
  const right = goodTest().summary();
  const wrong = goodTest().lines.map((line, index) => {
    const { t, ...rest } = JSON.parse(line) as { t: number };
    return JSON.stringify({ t: t + (index < 40 ? -180 : 25) * MINUTE, ...rest });
  });
  const summary = summarise(parseLog(wrong.join("\n")));
  assert.ok(summary);
  assert.deepEqual(summary.messages, right.messages);
  assert.equal(summary.durationMs, right.durationMs);
  assert.equal(summary.startedAt, right.startedAt);
  assert.match(summary.warnings.join("\n"), /El reloj del móvil va 3 h 0 min atrasado/);
});

test("a log cut by a crash is read up to its last whole line", () => {
  const log = goodTest().lines.join("\n");
  const entries = parseLog(`${log}\n{"t":1,"m":2,"e":"re`);
  assert.equal(entries.length, goodTest().lines.length);
  assert.deepEqual(parseLog("\n\nno es json\n{}\nnull\n"), []);
});

test("switching the phone off and on is a gap and not a jump back", () => {
  const phone = new Phone().start().quiet(0, MINUTE);
  phone.boot = -3 * MINUTE;
  const summary = phone.write(4 * MINUTE, "restart").ok(4 * MINUTE + 100).stop(EVERY).summary();
  assert.equal(summary.durationMs, EVERY);
  assert.equal(summary.longestSilence?.ms, 3 * MINUTE + 5 * SECOND + 100);
});

test("the battery only counts while the charger is out", () => {
  const phone = new Phone().start();
  phone.write(0, "bat", { pct: 80, plugged: true, mah: 4000 });
  phone.write(30 * MINUTE, "bat", { pct: 90, plugged: false, mah: 4500 });
  phone.write(90 * MINUTE, "bat", { pct: 85, plugged: false, mah: 4260 });
  phone.write(150 * MINUTE, "bat", { pct: 80, plugged: false, mah: 4020 });
  const { battery, warnings } = phone.stop(150 * MINUTE).summary();
  assert.deepEqual(battery, { from: 80, to: 80, perHour: 5, mahPerHour: 240 });
  assert.match(warnings.join("\n"), /estuvo enchufado/);
});

test("a short test gives no battery per hour", () => {
  const phone = new Phone().start();
  phone.write(0, "bat", { pct: 80, plugged: false }).write(5 * MINUTE, "bat", { pct: 79, plugged: false });
  assert.deepEqual(phone.stop(5 * MINUTE).summary().battery, { from: 80, to: 79, perHour: null, mahPerHour: null });
});

test("warns of what the numbers cannot see", () => {
  const phone = new Phone().start().said(101, EVERY + SECOND, { vol: 0, focus: false });
  const text = phone.stop(6 * MINUTE).summary().warnings.join("\n");
  assert.match(text, /1 mensaje se dijo con el volumen a cero/);
  assert.match(text, /En 1 mensaje el móvil no dejó bajar la música/);
});

test("a server that never answered", () => {
  const phone = new Phone().write(0, "start").fail(5 * SECOND, "ConnectException").fail(30 * SECOND, "ConnectException");
  const summary = phone.write(40 * SECOND, "stop", { why: "asked" }).summary();
  assert.equal(summary.made, 0);
  assert.match(summary.warnings.join("\n"), /El servidor no contestó nunca/);
  assert.match(phone.report(), /no hubo ningún mensaje/);
});

test("the report is for reading, and carries the whole log", () => {
  const phone = goodTest();
  const report = phone.report();
  assert.match(report, /Empezó el 16\/12\/2026 a las 10:00:00, acabó a las 10:12:00 y duró 12 min 0 s\./);
  assert.match(report, /- 101, creado a las 10:05:00: llegó 2 s, empezó 3 s, acabó 8 s, con música/);
  assert.match(report, /Por dónde sonó: auriculares Bluetooth\./);
  assert.ok(report.includes(phone.lines.join("\n")));
  assert.equal(writeReport(""), "No hay ningún registro que contar.\n");
});

test("the report says which way of speaking the test measured", () => {
  const iphone = new Phone().start("B", IPHONE).quiet(0, EVERY).received(101, EVERY + SECOND)
    .said(101, EVERY + 2 * SECOND, { variant: "B" }).stop(6 * MINUTE);
  assert.equal(iphone.summary().variant, "B");
  assert.match(iphone.report(), /\nVariante de voz: B, la voz se genera aparte y suena como cualquier audio\.\n/);

  const android = new Phone().start("A").quiet(0, MINUTE).stop(MINUTE);
  assert.match(android.report(), /\nVariante de voz: A, la única que hay en Android\.\n/);

  // A «start» without it still has the voice's lines to go by.
  const fromTheVoice = new Phone().start(undefined, IPHONE).write(20, "voice", { ok: true, variant: "C" }).stop(MINUTE);
  assert.equal(fromTheVoice.summary().variant, "C");

  const old = goodTest();
  assert.equal(old.summary().variant, null);
  assert.deepEqual(old.summary().warnings, []);
  assert.match(old.report(), /\nVariante de voz: —\n/);
});

test("durations read like a person says them", () => {
  assert.equal(duration(4_400), "4 s");
  assert.equal(duration(190_000), "3 min 10 s");
  assert.equal(duration(5 * 3_600_000 + 2 * MINUTE), "5 h 2 min");
});
