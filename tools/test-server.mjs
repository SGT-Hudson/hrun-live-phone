#!/usr/bin/env node
/**
 * The test address: a numbered message every few minutes, and what is new since an id.
 *
 *   node test-server.mjs [--every 300] [--ttl 120] [--port 8787]
 *
 * No dependencies and no state. The id of a message is its place in time (id = made / every), so the
 * server can be restarted in the middle of a test and the numbers go on; `answer` can also be used
 * as it is on any host that only runs a function per request. Do not change --every during a test.
 *
 * On a Windows computer run it with the Node of Windows and not inside WSL: a phone cannot reach WSL
 * directly, and the clock of WSL may run fast.
 */
import { createServer } from "node:http";
import { networkInterfaces } from "node:os";
import { fileURLToPath } from "node:url";

const MOST_MESSAGES = 100;

/** What the server answers at `now` to a phone that has dealt with everything up to `since`. */
export function answer(now, since, { everyMs, ttlMs }) {
  const last = Math.floor(now / everyMs);
  const messages = [];
  if (since !== null) {
    for (let id = Math.max(since, last - MOST_MESSAGES) + 1; id <= last; id++) {
      messages.push({ id, made: id * everyMs, expires: id * everyMs + ttlMs, text: textOf(id, id * everyMs) });
    }
  }
  return { now, every: everyMs, last, next: (last + 1) * everyMs, messages };
}

/** Long enough to hear the music go down and come back, with the hour so that a delay is heard too. */
function textOf(id, made) {
  const hour = new Date(made).toLocaleTimeString("es-ES", {
    hour: "numeric",
    minute: "2-digit",
    timeZone: "Europe/Madrid",
  });
  return `Mensaje ${id % 1000}. Creado a las ${hour}. Esto es una prueba de voz.`;
}

/** `?since=` as a number, or null when it is missing or not one: then the phone only gets the last id. */
export function sinceOf(url) {
  const value = new URL(url, "http://localhost").searchParams.get("since");
  return value !== null && /^\d{1,15}$/.test(value) ? Number(value) : null;
}

function option(name, fallback) {
  const at = process.argv.indexOf(`--${name}`);
  if (at < 0) return fallback;
  const value = Number(process.argv[at + 1]);
  if (!Number.isInteger(value) || value <= 0) {
    console.error(`--${name} necesita un número entero mayor que cero`);
    process.exit(1);
  }
  return value;
}

function main() {
  const times = { everyMs: option("every", 300) * 1000, ttlMs: option("ttl", 120) * 1000 };
  const port = option("port", 8787);

  // The computer may set its clock back while the test runs. Here the time then waits instead.
  let latest = 0;
  const clock = () => (latest = Math.max(latest, Date.now()));
  const say = (text) => console.log(`${new Date(clock()).toLocaleTimeString("es-ES")}  ${text}`);

  let lastAsked = null;
  const server = createServer((request, response) => {
    const now = clock();
    const since = sinceOf(request.url);
    const body = answer(now, since, times);
    if (lastAsked !== null && now - lastAsked > 15_000) {
      say(`el móvil vuelve a preguntar tras ${Math.round((now - lastAsked) / 1000)} s de silencio`);
    }
    if (since === null) say("una prueba nueva, o alguien que ha abierto la dirección");
    for (const { id, made } of body.messages) {
      say(`mensaje ${id % 1000} recogido ${Math.round((now - made) / 1000)} s después de crearlo`);
    }
    lastAsked = now;
    response.writeHead(200, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
    response.end(JSON.stringify(body));
  });

  server.on("error", (error) => {
    console.error(error.code === "EADDRINUSE" ? `El puerto ${port} ya está ocupado: prueba con --port 8788` : error);
    process.exit(1);
  });
  server.listen(port, "0.0.0.0", () => {
    console.log(`Un mensaje cada ${times.everyMs / 1000} s; caduca a los ${times.ttlMs / 1000} s. Para parar: Ctrl+C.`);
    const homes = homeAddresses();
    if (homes.length === 0) console.log("No encuentro la dirección de este ordenador en la red de casa.");
    for (const { name, address } of homes) console.log(`En el móvil escribe:  http://${address}:${port}   (${name})`);
  });
}

/** This computer's addresses on the home network, without the ones of virtual machines. */
function homeAddresses() {
  return Object.entries(networkInterfaces())
    .filter(([name]) => !/vEthernet|WSL|docker|^br-|^veth|VirtualBox|VMware/i.test(name))
    .flatMap(([name, all]) => all.map(({ family, internal, address }) => ({ name, family, internal, address })))
    .filter(({ family, internal, address }) => family === "IPv4" && !internal && !address.startsWith("169.254."));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) main();
