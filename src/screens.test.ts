import assert from "node:assert/strict";
import { test } from "node:test";

import type { RaceChecks } from "../modules/race";
import { checklist } from "./checklist.ts";
import { cheerLines } from "./cheers.ts";
import { cleanCode, codeOfLink, showCode } from "./code.ts";
import { pair } from "./pair.ts";
import { onLink, raceState, screenOf } from "./screen.ts";
import { nameOf, readSession } from "./session.ts";
import { ago, hour, left } from "./text.ts";

process.env.TZ = "Europe/Madrid";

const LINKED = '{"label":"Carrera de ejemplo","runner":"Nombre","start_at":1804923000000,"expires_at":1805100000000}';
const CODE = "K7QM4TXP";

test("a typed code is read as the server reads it", () => {
  assert.equal(cleanCode("k7qm-4txp"), CODE);
  assert.equal(cleanCode(" K7QM 4TXP "), CODE);
  assert.equal(cleanCode("oil0-oil0"), "01100110");
  assert.equal(cleanCode("K7QM–4TXPZZ"), CODE);
  assert.equal(showCode(CODE), "K7QM-4TXP");
});

test("only the link of the QR's page carries a code", () => {
  assert.equal(codeOfLink("hrunlive://pair?c=K7QM4TXP"), CODE);
  assert.equal(codeOfLink("hrunlive://pair/?c=k7qm-4txp"), CODE);
  assert.equal(codeOfLink("hrunlive://pair?c=K7QM4TXPZZZZ"), null);
  assert.equal(codeOfLink("hrunlive://pair?c=K7QM"), null);
  assert.equal(codeOfLink("hrunlive://other?c=K7QM4TXP"), null);
  assert.equal(codeOfLink("https://live.hudsn.app/m/K7QM4TXP"), null);
  assert.equal(codeOfLink(null), null);
});

test("the screen follows what the native half says", () => {
  const nothing = { details: false, greeting: false };
  assert.equal(screenOf({ session: null, running: false }, nothing), "link");
  assert.equal(screenOf({ session: LINKED, running: false }, { details: false, greeting: true }), "linked");
  assert.equal(screenOf({ session: LINKED, running: false }, nothing), "before");
  assert.equal(screenOf({ session: LINKED, running: true }, nothing), "race");
  assert.equal(screenOf({ session: LINKED, running: true }, { details: true, greeting: false }), "details");
  assert.equal(screenOf({ session: LINKED, running: false }, { details: true, greeting: false }), "details");
  // The server ending the link leaves nothing to look at.
  assert.equal(screenOf({ session: null, running: false }, { details: true, greeting: true }), "link");
});

test("a link pairs by itself only on a phone that is not linked", () => {
  const free = { session: null, code: null, running: false };
  const linked = { session: LINKED, code: "AAAA1111", running: false };
  assert.equal(onLink(free, CODE), "pair");
  assert.equal(onLink(free, null), "ignore");
  assert.equal(onLink(linked, CODE), "ask");
  assert.equal(onLink(linked, "AAAA1111"), "ignore");
  assert.equal(onLink({ ...free, code: "AAAA1111" }, "AAAA1111"), "ignore");
  assert.equal(onLink({ ...linked, running: true }, CODE), "ignore");
});

test("what the race screen says", () => {
  const heard = { silentMs: 3000, answeredAgoMs: 3000, output: "bluetooth", voiceFails: false } as const;
  assert.deepEqual(raceState(heard), { wrong: false, title: "Escuchando", detail: "Respuesta hace 3 s" });
  assert.deepEqual(raceState({ ...heard, silentMs: 135_000, answeredAgoMs: 135_000 }), {
    wrong: true,
    title: "Sin conexión",
    detail: "Desde hace 2 min. Te leo lo que llegue a tiempo.",
  });
  assert.equal(raceState({ ...heard, silentMs: 1000, answeredAgoMs: null }).detail, "Esperando la primera respuesta");
  assert.equal(raceState({ ...heard, silentMs: 31_000, answeredAgoMs: null }).wrong, true);
});

test("the race screen does not say that all is well while nothing is read", () => {
  const deaf = { silentMs: 3000, answeredAgoMs: 3000, output: "speaker", voiceFails: false } as const;
  assert.deepEqual(raceState(deaf), { wrong: true, title: "Sin auriculares: no te leo nada", detail: "Respuesta hace 3 s" });
  assert.deepEqual(raceState({ ...deaf, output: "wire", voiceFails: true }), { wrong: true, title: "La voz falla: no te leo nada", detail: "Respuesta hace 3 s" });
  // What he can put right goes first, and nothing is promised for when the network is back.
  assert.deepEqual(raceState({ ...deaf, voiceFails: true, silentMs: 135_000 }), {
    wrong: true,
    title: "Sin auriculares: no te leo nada",
    detail: "Sin conexión desde hace 2 min",
  });
  assert.equal(raceState({ ...deaf, output: "other" }).wrong, false);
});

test("times", () => {
  assert.deepEqual([0, 59_999, 60_000, 3_600_000, 3_900_000].map(ago), ["0 s", "59 s", "1 min", "1 h", "1 h 5 min"]);
  assert.deepEqual([220_000, 219_001, 300_000, 1, 0].map(left), ["3:40", "3:40", "5:00", "0:01", "0:00"]);
  assert.equal(hour(1804923000000), "8:30");
});

test("the race, from the server and from what is kept of it", () => {
  const session = readSession(LINKED);
  assert.ok(session);
  assert.equal(nameOf(session), "Carrera de ejemplo · Nombre");
  assert.equal(nameOf({ ...session, runner: null }), "Carrera de ejemplo");
  assert.equal(readSession("{"), null);
  assert.equal(readSession(null), null);
  assert.equal(readSession({ runner: "Nombre" }), null);
});

const answering = (status: number, body: string) => (async () => new Response(body, { status })) as typeof fetch;
const PHONE = { platform: "android", app: "0.9.0", os: "Android 17" };

test("pairing", async () => {
  let asked: { url: string; body: unknown } | null = null;
  const spy = (async (url: string, init: RequestInit) => {
    asked = { url, body: JSON.parse(String(init.body)) };
    return new Response(`{"key":"secret","session":${LINKED}}`, { status: 200 });
  }) as unknown as typeof fetch;
  assert.deepEqual(await pair("https://live.hudsn.app", CODE, PHONE, spy), { key: "secret", session: LINKED });
  assert.deepEqual(asked, { url: "https://live.hudsn.app/api/phone/pair", body: { code: CODE, ...PHONE } });

  assert.deepEqual(await pair("x", CODE, PHONE, answering(404, '{"error":"code"}')), { error: "code" });
  assert.deepEqual(await pair("x", CODE, PHONE, answering(429, "Too Many Requests")), { error: "many" });
  // A server without these routes, one of ours that fails, a hotel's page, and no network.
  assert.deepEqual(await pair("x", CODE, PHONE, answering(404, "<html>")), { error: "offline" });
  assert.deepEqual(await pair("x", CODE, PHONE, answering(503, '{"error":"upstream"}')), { error: "offline" });
  assert.deepEqual(await pair("x", CODE, PHONE, answering(500, "")), { error: "offline" });
  assert.deepEqual(await pair("x", CODE, PHONE, answering(200, "<html>")), { error: "offline" });
  assert.deepEqual(await pair("x", CODE, PHONE, answering(200, "{}")), { error: "offline" });
  assert.deepEqual(await pair("x", CODE, PHONE, (async () => Promise.reject(new TypeError())) as unknown as typeof fetch), { error: "offline" });
});

const IPHONE: RaceChecks = {
  output: "bluetooth", outputName: "AirPods", music: false, volume: 60, saver: false, plugged: false, trial: null, cheers: [], location: "granted", notices: null, exempt: null,
};
const ANDROID: RaceChecks = { ...IPHONE, location: null, notices: true, exempt: true };
const FINE = { answers: true, battery: 90 };
const row = (rows: ReturnType<typeof checklist>, title: string) => rows.find((one) => one.title === title);

test("the test cheers, and what each one's button does", () => {
  // 8:05 in Madrid.
  const cheer = { who: "Marta", ms: 6400, made: Date.UTC(2027, 2, 14, 7, 5), heard: false, is: "ready" } as const;
  const lines = cheerLines([
    { ...cheer, id: 1 }, { ...cheer, id: 2, who: "Pau", ms: 15_500, heard: true }, { ...cheer, id: 3, is: "coming" }, { ...cheer, id: 4, is: "playing" }, { ...cheer, id: 5, ms: 700, is: "failed" },
  ]);
  assert.deepEqual(lines.map(({ id, title, text, wrong, button }) => [id, title, text, wrong, button]), [
    [5, "Ánimo de prueba de Marta", "No se ha podido oír: prueba otra vez", true, "play"],
    [4, "Ánimo de prueba de Marta", "Sonando…", false, "stop"],
    [3, "Ánimo de prueba de Marta", "0:06 · bajando…", false, null],
    [2, "Ánimo de prueba de Pau", "0:15 · ya ha sonado", false, "play"],
    [1, "Ánimo de prueba de Marta", "0:06 · grabado a las 8:05", false, "play"],
  ]);
});

test("the checklist of each phone, in the order of the drawing", () => {
  assert.deepEqual(checklist(FINE, IPHONE, null).map(({ title }) => title), ["Auriculares", "Música", "Voz", "Conexión", "Batería", "Ahorro de batería", "Ubicación"]);
  assert.deepEqual(checklist(FINE, { ...ANDROID, volume: 20 }, null).map(({ title }) => title), [
    "Auriculares", "Música", "Voz", "Conexión", "Batería", "Ahorro de batería", "Notificaciones", "Permiso de batería", "Volumen",
  ]);
});

test("what each row says", () => {
  assert.equal(row(checklist(FINE, IPHONE, null), "Auriculares")?.text, "AirPods conectados");
  assert.equal(row(checklist(FINE, { ...IPHONE, outputName: null }, null), "Auriculares")?.text, "Auriculares conectados");
  assert.equal(row(checklist(FINE, { ...IPHONE, output: "speaker" }, null), "Auriculares")?.is, "warn");
  assert.deepEqual(row(checklist({ ...FINE, battery: 74 }, IPHONE, null), "Batería"), { title: "Batería", is: "warn", text: "74 %: cárgalo antes de salir" });
  assert.equal(row(checklist({ ...FINE, battery: 74 }, { ...IPHONE, plugged: true }, null), "Batería")?.is, "todo");
  assert.equal(row(checklist({ ...FINE, answers: false }, IPHONE, null), "Conexión")?.is, "warn");
  assert.equal(row(checklist(FINE, { ...ANDROID, exempt: false }, null), "Permiso de batería")?.action?.does, "exemption");
  assert.equal(row(checklist(FINE, { ...IPHONE, location: "denied" }, null), "Ubicación")?.action?.does, "settings");
});

test("the voice's row asks, tries and believes his ears", () => {
  const says = (trial: RaceChecks["trial"], heard: boolean | null) => {
    const { is, text, action } = row(checklist(FINE, { ...IPHONE, trial }, heard), "Voz") ?? {};
    return [is, text, action?.does];
  };
  assert.deepEqual(says(null, null), ["todo", "¿La oyes sobre la música?", "voice"]);
  assert.deepEqual(says("speaking", null), ["todo", "Sonando…", undefined]);
  assert.deepEqual(says("said", null), ["todo", "¿La has oído y la música ha vuelto?", "heard"]);
  assert.deepEqual(says("said", true), ["ok", "La oyes bien", "voice"]);
  assert.deepEqual(says("said", false), ["warn", "Sube el volumen y prueba otra vez", "voice"]);
  assert.equal(says("failed", null)[0], "warn");
});
