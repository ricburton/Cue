import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import worker, { normalizeDocument, mergeDocuments, normalizeProgress, mergeProgress, normalizeNotes, mergeNotes, normalizeListening, mergeListening, sha256, LIMITS } from "../worker.mjs";

const token = "a".repeat(43); // Synthetic test credential; never used in deployment.
const base = "moments/test-library/";
const currentKey = `${base}current.json`;
const first = { id: "AAAAAAAA-BBBB-CCCC-DDDD-000000000001", videoIdentifier: "catalog:track-one",
  timestamp: 1234.125, createdAt: 812345678.123456 };
const second = { id: "aaaaaaaa-bbbb-cccc-dddd-000000000002", videoIdentifier: "photo:exact-original-id",
  timestamp: 0, createdAt: -0.25 };
const doc = (bookmarks = [], deletedIDs = []) => ({ schemaVersion: 1, bookmarks, deletedIDs });

class FakeR2 {
  data = new Map();
  writes = [];
  conflicts = 0;
  beforePut = null;
  beforeGetReturn = null;
  failBackup = false;
  corruptBackup = false;
  failCurrent = false;
  forceConflicts = 0;
  makeObject(key, saved) {
    return { key, size: Buffer.byteLength(saved.body), etag: saved.etag, httpEtag: `"${saved.etag}"`,
      uploaded: new Date("2026-09-28T00:00:00Z"), customMetadata: saved.customMetadata,
      text: async () => saved.body };
  }
  async get(key) {
    const saved = this.data.get(key);
    const result = saved ? this.makeObject(key, saved) : null;
    if (this.beforeGetReturn) await this.beforeGetReturn(key, result);
    return result;
  }
  async put(key, body, options = {}) {
    if (this.beforePut) await this.beforePut(key, body, options);
    if (key.includes("/revisions/") && this.failBackup) throw new Error("Synthetic R2 failure");
    if (key === currentKey && this.failCurrent) throw new Error("Synthetic current failure");
    const saved = this.data.get(key);
    const headers = options.onlyIf;
    assert.ok(headers instanceof Headers, "Every write must have a conditional precondition");
    if ((headers.get("If-None-Match") === "*" && saved) ||
        (headers.has("If-Match") && (!saved || headers.get("If-Match") !== `"${saved.etag}"`)) ||
        (key === currentKey && this.forceConflicts-- > 0)) {
      this.conflicts++;
      return null;
    }
    assert.equal(options.sha256, createHash("sha256").update(body).digest("hex"));
    assert.equal(options.httpMetadata.cacheControl, "private, no-store");
    const stored = { body: key.includes("/revisions/") && this.corruptBackup ? body.replace("1234.125", "1234.126") : body,
      etag: createHash("sha256").update(body).digest("hex"), customMetadata: options.customMetadata };
    this.data.set(key, stored);
    this.writes.push({ key, body });
    return this.makeObject(key, stored);
  }
  async list({ prefix, cursor, limit }) {
    const items = [...this.data.entries()].filter(([key]) => key.startsWith(prefix)).sort(([a], [b]) => a.localeCompare(b));
    const start = Number(cursor || 0);
    const objects = items.slice(start, start + limit).map(([key, saved]) => this.makeObject(key, saved));
    const truncated = start + objects.length < items.length;
    return { objects, truncated, cursor: truncated ? String(start + objects.length) : undefined };
  }
  state() { return this.data.has(currentKey) ? JSON.parse(this.data.get(currentKey).body) : null; }
  revisions() { return [...this.data.keys()].filter(key => key.includes("/revisions/")); }
}
async function environment() {
  return { MOMENTS_TOKEN_SHA256: await sha256(token), MOMENTS_LIBRARY: "test-library", MOMENTS_BUCKET: new FakeR2() };
}
function request(path = "/v1/moments/sync", payload = doc([first]), extra = {}) {
  const method = extra.method || "POST";
  return new Request(`https://moments.example${path}`, { method,
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json", ...extra.headers },
    ...(method === "GET" ? {} : { body: extra.raw ?? JSON.stringify(payload) }) });
}
async function send(env, payload = doc([first])) {
  const result = await worker.fetch(request("/v1/moments/sync", payload), env);
  return { status: result.status, body: await result.json() };
}
function gateReads(bucket, count) {
  let reads = 0, release;
  const ready = new Promise(resolve => { release = resolve; });
  bucket.beforeGetReturn = async key => {
    if (key !== currentKey || reads >= count) return;
    reads++;
    if (reads === count) release();
    await ready;
  };
}

test("normalization preserves exact fractional positions, identifiers and Date epoch numbers", () => {
  const result = normalizeDocument(doc([second, first, first]));
  assert.equal(result.bookmarks.length, 2);
  assert.deepEqual(result.bookmarks[0], { ...first, id: first.id.toLowerCase() });
  assert.deepEqual(result.bookmarks[1], second);
});

test("first save verifies immutable full-state backup before current and reports its revision", async () => {
  const env = await environment();
  const result = await send(env);
  assert.equal(result.status, 200);
  assert.equal(result.body.revision, await sha256(JSON.stringify(normalizeDocument(doc([first])))));
  assert.ok(Number.isFinite(Date.parse(result.body.backedUpAt)));
  const writes = env.MOMENTS_BUCKET.writes;
  assert.equal(writes.length, 2);
  assert.equal(writes[0].key, `${base}revisions/${result.body.revision}.json`);
  assert.equal(writes[1].key, currentKey);
  assert.equal(writes[0].body, writes[1].body);
});

test("retry after lost successful response does not create or rewrite objects", async () => {
  const env = await environment();
  const firstResult = await send(env);
  const retry = await send(env);
  assert.equal(retry.status, 200);
  assert.deepEqual(retry.body, firstResult.body);
  assert.equal(env.MOMENTS_BUCKET.writes.length, 2);
});

test("concurrent different saves both survive a real compare-and-swap conflict", async () => {
  const env = await environment();
  gateReads(env.MOMENTS_BUCKET, 2);
  const results = await Promise.all([send(env, doc([first])), send(env, doc([second]))]);
  assert.deepEqual(results.map(result => result.status), [200, 200]);
  assert.equal(env.MOMENTS_BUCKET.state().bookmarks.length, 2);
  assert.ok(env.MOMENTS_BUCKET.conflicts >= 1);
});

test("concurrent identical saves share the original immutable revision and timestamp", async () => {
  const env = await environment();
  gateReads(env.MOMENTS_BUCKET, 2);
  const results = await Promise.all([send(env), send(env)]);
  assert.deepEqual(results[0], results[1]);
  assert.equal(env.MOMENTS_BUCKET.revisions().length, 1);
  assert.equal(env.MOMENTS_BUCKET.writes.filter(write => write.key === currentKey).length, 1);
});

test("permanent deletion beats stale uploads and preserves the previous recovery revision", async () => {
  const env = await environment();
  const original = await send(env);
  const removed = await send(env, doc([], [first.id]));
  const stale = await send(env, doc([first]));
  assert.deepEqual(stale, removed);
  assert.deepEqual(stale.body.bookmarks, []);
  assert.deepEqual(stale.body.deletedIDs, [first.id.toLowerCase()]);
  const recovery = await worker.fetch(request(`/v1/moments/revisions/${original.body.revision}`, null, { method: "GET" }), env);
  assert.deepEqual(await recovery.json(), original.body);
});

test("concurrent delete and addition preserve tombstone plus independent bookmark", async () => {
  const env = await environment();
  await send(env);
  gateReads(env.MOMENTS_BUCKET, 2);
  const results = await Promise.all([send(env, doc([], [first.id])), send(env, doc([first, second]))]);
  assert.deepEqual(results.map(result => result.status), [200, 200]);
  assert.deepEqual(env.MOMENTS_BUCKET.state().bookmarks, [second]);
  assert.deepEqual(env.MOMENTS_BUCKET.state().deletedIDs, [first.id.toLowerCase()]);
});

test("same live UUID with different immutable payload returns conflict without mutation", async () => {
  const env = await environment();
  await send(env);
  const saved = env.MOMENTS_BUCKET.state();
  const result = await send(env, doc([{ ...first, timestamp: 999 }]));
  assert.equal(result.status, 409);
  assert.equal(result.body.error, "bookmark_id_conflict");
  assert.deepEqual(env.MOMENTS_BUCKET.state(), saved);
  assert.equal(env.MOMENTS_BUCKET.writes.length, 2);
});

test("UUID case and repeated tombstones are normalized; an explicit tombstone wins", () => {
  assert.deepEqual(normalizeDocument(doc([first], [first.id, first.id.toLowerCase()])), doc([], [first.id.toLowerCase()]));
  const merged = mergeDocuments(normalizeDocument(doc([first])), normalizeDocument(doc([], [first.id])));
  assert.deepEqual(merged, doc([], [first.id.toLowerCase()]));
});

test("two conflicting records inside one request fail even before a current state exists", async () => {
  const env = await environment();
  const result = await send(env, doc([first, { ...first, videoIdentifier: "different" }]));
  assert.equal(result.status, 409);
  assert.equal(env.MOMENTS_BUCKET.writes.length, 0);
});

for (const payload of [null, {}, { ...doc(), schemaVersion: 2 }, { ...doc(), bookmarks: null },
  doc([{ ...first, id: "not-a-uuid" }]), doc([{ ...first, timestamp: -1 }]),
  doc([{ ...first, timestamp: "12" }]), doc([{ ...first, createdAt: null }]),
  doc([{ ...first, videoIdentifier: "" }]), doc([{ ...first, videoIdentifier: "secret\u0000value" }]),
  doc([], ["bad"]), doc([{ ...first, videoIdentifier: "é".repeat(513) }])]) {
  test(`invalid payload ${JSON.stringify(payload).slice(0, 100)} is rejected without mutation`, async () => {
    const env = await environment();
    assert.equal((await send(env, payload)).status, 400);
    assert.equal(env.MOMENTS_BUCKET.writes.length, 0);
  });
}

test("non-finite numbers are rejected by the production validator", () => {
  for (const value of [NaN, Infinity, -Infinity]) {
    assert.throws(() => normalizeDocument(doc([{ ...first, timestamp: value }])));
    assert.throws(() => normalizeDocument(doc([{ ...first, createdAt: value }])));
  }
});

test("record count and streamed body caps reject before any bucket writes", async () => {
  const env = await environment();
  assert.equal((await send(env, doc(Array(LIMITS.bookmarks + 1).fill(first)))).status, 413);
  const oversized = await worker.fetch(request(undefined, null, { raw: " ".repeat(LIMITS.bodyBytes + 1) }), env);
  assert.equal(oversized.status, 413);
  assert.equal(env.MOMENTS_BUCKET.writes.length, 0);
});

test("missing, malformed or wrong credentials cannot read or mutate any route", async () => {
  const env = await environment();
  for (const authorization of ["", "Bearer short", `Bearer ${"b".repeat(43)}`, `bearer ${token}`]) {
    for (const [path, method] of [["/v1/moments/sync", "POST"], ["/v1/moments", "GET"], ["/v1/moments/revisions", "GET"]]) {
      const result = await worker.fetch(request(path, doc([first]), { method, headers: { Authorization: authorization } }), env);
      assert.equal(result.status, 401);
      assert.equal(result.headers.get("Cache-Control"), "no-store");
    }
  }
  assert.equal(env.MOMENTS_BUCKET.writes.length, 0);
});

test("missing server secret fails closed", async () => {
  const env = await environment();
  delete env.MOMENTS_TOKEN_SHA256;
  assert.equal((await send(env)).status, 503);
  assert.equal(env.MOMENTS_BUCKET.writes.length, 0);
});

test("malformed JSON, invalid UTF-8 and wrong content type never mutate state", async () => {
  const env = await environment();
  for (const raw of ["{invalid", "{\"schemaVersion\":1,\"bookmarks\":NaN}", new Uint8Array([0xff])]) {
    assert.equal((await worker.fetch(request(undefined, null, { raw }), env)).status, 400);
  }
  assert.equal((await worker.fetch(request(undefined, doc(), { headers: { "Content-Type": "text/plain" } }), env)).status, 415);
  assert.equal(env.MOMENTS_BUCKET.writes.length, 0);
});

test("backup write failure never promotes current or acknowledges save", async () => {
  const env = await environment();
  env.MOMENTS_BUCKET.failBackup = true;
  assert.equal((await send(env)).status, 503);
  assert.equal(env.MOMENTS_BUCKET.state(), null);
});

test("corrupted full-body backup readback never promotes current", async () => {
  const env = await environment();
  env.MOMENTS_BUCKET.corruptBackup = true;
  assert.equal((await send(env)).status, 503);
  assert.equal(env.MOMENTS_BUCKET.state(), null);
});

test("failure after backup but before current remains retryable without rewriting backup", async () => {
  const env = await environment();
  env.MOMENTS_BUCKET.failCurrent = true;
  assert.equal((await send(env)).status, 503);
  const before = [...env.MOMENTS_BUCKET.data.entries()].map(([key, value]) => [key, value.body]);
  env.MOMENTS_BUCKET.failCurrent = false;
  assert.equal((await send(env)).status, 200);
  for (const [key, body] of before) assert.equal(env.MOMENTS_BUCKET.data.get(key).body, body);
  assert.equal(env.MOMENTS_BUCKET.revisions().length, 1);
});

test("bounded compare-and-swap exhaustion returns retryable error and no false success", async () => {
  const env = await environment();
  env.MOMENTS_BUCKET.forceConflicts = LIMITS.attempts;
  const result = await send(env);
  assert.equal(result.status, 503);
  assert.equal(result.body.error, "sync_busy_retry");
  assert.equal(env.MOMENTS_BUCKET.conflicts, LIMITS.attempts);
  assert.equal(env.MOMENTS_BUCKET.state(), null);
  assert.equal((await send(env)).status, 200);
});

test("GET checks current and its backup; missing backup is a failure", async () => {
  const env = await environment();
  let result = await worker.fetch(request("/v1/moments", null, { method: "GET" }), env);
  assert.deepEqual(await result.json(), { ...doc(), revision: null, backedUpAt: null });
  const saved = await send(env);
  result = await worker.fetch(request("/v1/moments", null, { method: "GET" }), env);
  assert.deepEqual(await result.json(), saved.body);
  env.MOMENTS_BUCKET.data.delete(`${base}revisions/${saved.body.revision}.json`);
  result = await worker.fetch(request("/v1/moments", null, { method: "GET" }), env);
  assert.equal(result.status, 503);
});

test("authenticated recovery listing stays within this library's dedicated prefix", async () => {
  const env = await environment();
  await send(env);
  await send(env, doc([second]));
  env.MOMENTS_BUCKET.data.set("backups/unrelated.json", { body: "do not expose", etag: "x" });
  const result = await worker.fetch(request("/v1/moments/revisions", null, { method: "GET" }), env);
  const listing = await result.json();
  assert.equal(listing.revisions.length, 2);
  assert.ok(listing.revisions.every(item => /^[0-9a-f]{64}$/.test(item.revision)));
  assert.equal(listing.truncated, false);
  assert.equal(listing.cursor, null);
  const unknown = await worker.fetch(request(`/v1/moments/revisions/${"0".repeat(64)}`, null, { method: "GET" }), env);
  assert.equal(unknown.status, 404);
});

test("unrelated private objects, media and caller-supplied namespace are untouched", async () => {
  const env = await environment();
  env.MOMENTS_BUCKET.data.set("originals/keep.mp4", { body: "media", etag: "x" });
  const result = await send(env, { ...doc([first]), library: "other", token: "must not persist" });
  assert.equal(result.status, 200);
  assert.equal(env.MOMENTS_BUCKET.data.get("originals/keep.mp4").body, "media");
  assert.ok(env.MOMENTS_BUCKET.writes.every(write => write.key.startsWith(base) && !write.body.includes("must not persist")));
});

const progress = entries => ({ schemaVersion: 1, entries });
async function sendProgress(env, payload) {
  const result = await worker.fetch(request("/v1/progress/sync", payload), env);
  return { status: result.status, body: await result.json() };
}

test("progress: newest save wins per mix in either order, ties keep the further position", () => {
  const phone = progress({ "catalog:a": { position: 600, updatedAt: 100 }, "catalog:b": { position: 10, updatedAt: 300 } });
  const mac = progress({ "catalog:a": { position: 1200, updatedAt: 200 }, "catalog:b": { position: 50, updatedAt: 250 } });
  for (const result of [mergeProgress(phone, mac), mergeProgress(mac, phone)]) {
    assert.equal(result.entries["catalog:a"].position, 1200);
    assert.equal(result.entries["catalog:b"].position, 10);
  }
  const tie = mergeProgress(progress({ x: { position: 5, updatedAt: 1 } }), progress({ x: { position: 9, updatedAt: 1 } }));
  assert.equal(tie.entries.x.position, 9);
});

test("progress: invalid entries are rejected", () => {
  for (const bad of [progress({ x: { position: -1, updatedAt: 1 } }), progress({ x: { position: 1 } }),
    progress({ "": { position: 1, updatedAt: 1 } }), progress({ x: { position: 1, updatedAt: 1, extra: 1 } }),
    { schemaVersion: 2, entries: {} }, { schemaVersion: 1, entries: [] }]) {
    assert.throws(() => normalizeProgress(bad));
  }
});

test("progress: HTTP round trip stores privately and skips unchanged writes", async () => {
  const env = await environment();
  const first = await sendProgress(env, progress({ "catalog:a": { position: 90.5, updatedAt: 800000000 } }));
  assert.equal(first.status, 200);
  const again = await sendProgress(env, progress({}));
  assert.equal(again.body.entries["catalog:a"].position, 90.5);
  const older = await sendProgress(env, progress({ "catalog:a": { position: 5, updatedAt: 1 } }));
  assert.equal(older.body.entries["catalog:a"].position, 90.5);
  const writes = env.MOMENTS_BUCKET.writes.filter(write => write.key === `${base}progress.json`);
  assert.equal(writes.length, 1);
  assert.equal((await worker.fetch(new Request("https://moments.example/v1/progress/sync", { method: "POST",
    headers: { "Content-Type": "application/json" }, body: "{}" }), env)).status, 401);
});

test("progress: concurrent devices both land", async () => {
  const env = await environment();
  const results = await Promise.all([
    sendProgress(env, progress({ "catalog:a": { position: 1, updatedAt: 10 } })),
    sendProgress(env, progress({ "catalog:b": { position: 2, updatedAt: 20 } }))]);
  assert.deepEqual(results.map(result => result.status), [200, 200]);
  const stored = JSON.parse(env.MOMENTS_BUCKET.data.get(`${base}progress.json`).body);
  assert.deepEqual(Object.keys(stored.entries), ["catalog:a", "catalog:b"]);
});

test("restore: deleted moments return under new IDs, present seconds are skipped, reruns add nothing", async () => {
  const { restoredBookmarks } = await import("../restore.mjs");
  const a = { id: "aaaaaaaa-bbbb-cccc-dddd-00000000000a", videoIdentifier: "catalog:x", timestamp: 61, createdAt: 1 };
  const b = { id: "aaaaaaaa-bbbb-cccc-dddd-00000000000b", videoIdentifier: "catalog:x", timestamp: 5, createdAt: 1 };
  const c = { id: "aaaaaaaa-bbbb-cccc-dddd-00000000000c", videoIdentifier: "catalog:x", timestamp: 5.2, createdAt: 2 };
  const current = normalizeDocument(doc([c], [a.id, b.id]));
  const added = restoredBookmarks(current, doc([a, b]));
  assert.equal(added.length, 1);
  assert.notEqual(added[0].id, a.id);
  assert.equal(added[0].timestamp, 61);
  const after = mergeDocuments(current, normalizeDocument(doc(added)));
  assert.equal(restoredBookmarks(after, doc([a, b])).length, 0);
  assert.equal(mergeDocuments(after, normalizeDocument(doc([], [a.id]))).bookmarks.length, 2);
});

const notes = entries => ({ schemaVersion: 1, notes: entries });
test("notes: newest name wins in either order, empty clears, invalid rejected", async () => {
  const A = "aaaaaaaa-bbbb-cccc-dddd-00000000000a", B = "aaaaaaaa-bbbb-cccc-dddd-00000000000b";
  const phone = notes({ [A]: { text: "the drop", updatedAt: 100 }, [B]: { text: "", updatedAt: 300 } });
  const mac = notes({ [A.toUpperCase()]: { text: "Moby drop", updatedAt: 200 }, [B]: { text: "sunrise", updatedAt: 250 } });
  for (const result of [mergeNotes(normalizeNotes(phone), normalizeNotes(mac)), mergeNotes(normalizeNotes(mac), normalizeNotes(phone))]) {
    assert.equal(result.notes[A.toUpperCase()].text, "Moby drop");
    assert.equal(result.notes[B.toUpperCase()].text, "");
  }
  for (const bad of [notes({ nope: { text: "x", updatedAt: 1 } }), notes({ [A]: { text: "x".repeat(121), updatedAt: 1 } }),
    notes({ [A]: { text: "a\nb", updatedAt: 1 } }), notes({ [A]: { text: "x" } })]) {
    assert.throws(() => normalizeNotes(bad));
  }
  const env = await environment();
  const first = await worker.fetch(request("/v1/notes/sync", notes({ [A]: { text: "Moby drop", updatedAt: 1 } })), env);
  assert.equal(first.status, 200);
  const again = await (await worker.fetch(request("/v1/notes/sync", notes({})), env)).json();
  assert.equal(again.notes[A.toUpperCase()].text, "Moby drop");
});

test("listening: each device keeps its newest log; invalid rejected", async () => {
  const P = "aaaaaaaa-bbbb-cccc-dddd-00000000000a", M = "aaaaaaaa-bbbb-cccc-dddd-00000000000b";
  const log = (updatedAt, seconds) => ({ updatedAt, days: { "2026-09-29": { "catalog:x": seconds } }, titles: { "catalog:x": "Mix X" } });
  const first = normalizeListening({ schemaVersion: 1, devices: { [P]: log(10, 60), [M]: log(10, 30) } });
  const merged = mergeListening(mergeListening(first, normalizeListening({ schemaVersion: 1, devices: { [P]: log(20, 120) } })),
    normalizeListening({ schemaVersion: 1, devices: { [M]: log(5, 999) } }));
  assert.equal(merged.devices[P.toUpperCase()].days["2026-09-29"]["catalog:x"], 120);
  assert.equal(merged.devices[M.toUpperCase()].days["2026-09-29"]["catalog:x"], 30);
  for (const bad of [{ schemaVersion: 1, devices: { nope: log(1, 1) } },
    { schemaVersion: 1, devices: { [P]: { updatedAt: 1, days: { "29/09": {} }, titles: {} } } },
    { schemaVersion: 1, devices: { [P]: log(1, -5) } }]) {
    assert.throws(() => normalizeListening(bad));
  }
  const many = Object.fromEntries(Array.from({ length: 20 }, (_, n) =>
    [`${String(n + 1).padStart(8, "0")}-0000-4000-8000-${String(n + 1).padStart(12, "0")}`, log(n + 1, 1)]));
  const full = normalizeListening({ schemaVersion: 1, devices: many });
  const newcomer = "FFFFFFFF-0000-4000-8000-000000000FFF";
  const evicted = mergeListening(full, normalizeListening({ schemaVersion: 1, devices: { [newcomer]: log(99, 5) } }));
  assert.equal(Object.keys(evicted.devices).length, 20);
  assert.ok(evicted.devices[newcomer]);
  assert.ok(!evicted.devices["00000001-0000-4000-8000-000000000001"]);
  const broken = await environment();
  await broken.MOMENTS_BUCKET.put(`${base}listening.json`, '{"schemaVersion":1,"devices":{"nope":1}}', { onlyIf: new Headers({ "If-None-Match": "*" }),
    sha256: createHash("sha256").update('{"schemaVersion":1,"devices":{"nope":1}}').digest("hex"), httpMetadata: { cacheControl: "private, no-store" } });
  const rebuilt = await worker.fetch(request("/v1/listening/sync", { schemaVersion: 1, devices: { [P]: log(3, 30) } }), broken);
  assert.equal(rebuilt.status, 200, "a bad stored listening file is rebuilt, not refused forever");
  assert.deepEqual(Object.keys((await rebuilt.json()).devices), [P.toUpperCase()]);
  const env = await environment();
  assert.equal((await worker.fetch(request("/v1/listening/sync", { schemaVersion: 1, devices: { [P]: log(1, 60) } }), env)).status, 200);
  const again = await (await worker.fetch(request("/v1/listening/sync", { schemaVersion: 1, devices: {} }), env)).json();
  assert.equal(again.devices[P.toUpperCase()].days["2026-09-29"]["catalog:x"], 60);
});
