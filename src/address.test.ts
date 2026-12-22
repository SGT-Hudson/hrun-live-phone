import assert from "node:assert/strict";
import { test } from "node:test";

import { cleanAddress } from "./address.ts";

test("adds what a person leaves out", () => {
  assert.equal(cleanAddress("192.168.1.40:8787"), "http://192.168.1.40:8787/");
  assert.equal(cleanAddress("  http://192.168.1.40:8787/ "), "http://192.168.1.40:8787/");
  assert.equal(cleanAddress("HTTPS://Prueba.example.com/mensajes"), "https://prueba.example.com/mensajes");
});

test("leaves the question part to the app", () => {
  assert.equal(cleanAddress("http://192.168.1.40:8787/?since=3"), "http://192.168.1.40:8787/");
});

test("says no to what is not an address", () => {
  for (const typed of ["", "   ", "hola que tal", "ftp://a.b", "http://"]) assert.equal(cleanAddress(typed), null);
});
