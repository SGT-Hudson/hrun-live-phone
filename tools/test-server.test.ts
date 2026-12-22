import assert from "node:assert/strict";
import { test } from "node:test";

import { answer, sinceOf } from "./test-server.mjs";

const times = { everyMs: 300_000, ttlMs: 120_000 };
const at = (id: number, extra = 0) => id * 300_000 + extra;

test("a phone that asks for the first time gets the last id and no messages", () => {
  const got = answer(at(1000, 5_000), null, times);
  assert.deepEqual(got, { now: at(1000, 5_000), every: 300_000, last: 1000, next: at(1001), messages: [] });
});

test("only what is new since the id, with the moment each was made", () => {
  const { messages } = answer(at(1002, 1), 1000, times);
  assert.deepEqual(
    messages.map(({ id, made, expires }) => ({ id, made, expires })),
    [
      { id: 1001, made: at(1001), expires: at(1001, 120_000) },
      { id: 1002, made: at(1002), expires: at(1002, 120_000) },
    ],
  );
  assert.deepEqual(answer(at(1002, 1), 1002, times).messages, []);
});

test("a message exists from the very moment it is made", () => {
  assert.equal(answer(at(1001, -1), 1000, times).messages.length, 0);
  assert.equal(answer(at(1001), 1000, times).messages.length, 1);
});

test("an id from the future or from long ago does not break the answer", () => {
  assert.deepEqual(answer(at(1000), 5000, times).messages, []);
  assert.equal(answer(at(1000), 0, times).messages.length, 100);
});

test("the text carries a short number and the hour in Madrid", () => {
  const made = Date.UTC(2026, 11, 16, 9, 5);
  const [message] = answer(made, made / 300_000 - 1, times).messages;
  assert.match(message?.text ?? "", new RegExp(`^Mensaje ${(made / 300_000) % 1000}\\. Creado a las 10:05\\.`));
});

test("since must be a plain number", () => {
  assert.equal(sinceOf("/?since=12"), 12);
  assert.equal(sinceOf("/"), null);
  assert.equal(sinceOf("/?since="), null);
  assert.equal(sinceOf("/?since=-4"), null);
  assert.equal(sinceOf("/?since=abc"), null);
});

test("the hosted test address answers exactly as this server does", async () => {
  const hosted = await import("./test-address/api/[every].js");
  for (const [now, since] of [[at(1000, 5_000), null], [at(1002, 1), 1000], [at(1000), 0]] as const) {
    assert.deepEqual(hosted.answer(now, since, 300_000), answer(now, since, times));
  }
});
