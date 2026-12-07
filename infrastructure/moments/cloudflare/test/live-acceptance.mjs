// Explicit real-cloud fixture test. Production personal data is never used.
import fs from "node:fs/promises";
import path from "node:path";
import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";

const args = new Map();
for (let index = 2; index < process.argv.length; index += 2) args.set(process.argv[index], process.argv[index + 1]);
const endpoint = new URL(args.get("--endpoint"));
assert.equal(endpoint.protocol, "https:");
assert.match(endpoint.hostname, /^cue-moments-check\.[a-z0-9-]+\.workers\.dev$/);
assert.equal(endpoint.pathname, "/");
assert.equal(endpoint.search, "");
const connectionPath = args.get("--connection");
const stat = await fs.lstat(connectionPath);
assert.ok(stat.isFile() && !stat.isSymbolicLink() && (stat.mode & 0o077) === 0 && stat.uid === process.getuid());
const connection = JSON.parse(await fs.readFile(connectionPath, "utf8"));
const startedAt = new Date().toISOString();
const assertions = [];
async function call(route, body, authorized = true) {
  const result = await fetch(new URL(route, endpoint), { method: body === undefined ? "GET" : "POST",
    headers: { "Content-Type": "application/json", ...(authorized ? { Authorization: `Bearer ${connection.token}` } : {}) },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }) });
  return { status: result.status, body: await result.json() };
}
const document = (bookmarks = [], deletedIDs = []) => ({ schemaVersion: 1, bookmarks, deletedIDs });
function verify(state) {
  const canonical = { schemaVersion: 1, bookmarks: state.bookmarks.map(item => ({
    id: item.id, videoIdentifier: item.videoIdentifier, timestamp: item.timestamp, createdAt: item.createdAt })),
    deletedIDs: state.deletedIDs };
  assert.equal(createHash("sha256").update(JSON.stringify(canonical)).digest("hex"), state.revision);
  assert.ok(Number.isFinite(Date.parse(state.backedUpAt)));
}
assert.equal((await call("/v1/moments", undefined, false)).status, 401);
assertions.push("unauthenticated reads rejected");
const initial = await call("/v1/moments");
assert.equal(initial.status, 200);
assert.deepEqual(initial.body, { ...document(), revision: null, backedUpAt: null }, "Use a fresh isolated acceptance namespace");
const a = { id: randomUUID(), videoIdentifier: "synthetic:moment-a", timestamp: 1234.125, createdAt: 812345678.123456 };
const b = { ...a, id: randomUUID(), videoIdentifier: "synthetic:moment-b", timestamp: 12.75 };
const c = { ...a, id: randomUUID(), videoIdentifier: "synthetic:moment-c", timestamp: 0 };
assert.equal((await call("/v1/moments/sync", document([{ ...a, timestamp: -1 }]))).status, 400);
assertions.push("invalid position rejected");
const original = await call("/v1/moments/sync", document([a]));
assert.equal(original.status, 200);
verify(original.body);
assert.deepEqual(original.body.bookmarks, [a]);
assertions.push("exact fractional timestamps and creation dates backed up");
const concurrent = await Promise.all([call("/v1/moments/sync", document([b])), call("/v1/moments/sync", document([c]))]);
assert.deepEqual(concurrent.map(result => result.status), [200, 200]);
const merged = await call("/v1/moments");
assert.equal(merged.status, 200);
verify(merged.body);
assert.deepEqual(new Set(merged.body.bookmarks.map(item => item.id)), new Set([a.id, b.id, c.id]));
assertions.push("concurrent real R2 writes preserve both additions");
const retry = await call("/v1/moments/sync", document([a]));
assert.deepEqual(retry, merged);
assertions.push("lost-response retry retains revision and backup timestamp");
assert.equal((await call("/v1/moments/sync", document([{ ...a, timestamp: 1 }]))).status, 409);
assertions.push("immutable live UUID conflict rejected");
const deleted = await call("/v1/moments/sync", document([], [a.id]));
assert.equal(deleted.status, 200);
verify(deleted.body);
assert.equal(deleted.body.bookmarks.length, 2);
assert.deepEqual(deleted.body.deletedIDs, [a.id]);
const stale = await call("/v1/moments/sync", document([a]));
assert.deepEqual(stale, deleted);
assertions.push("permanent deletion wins over stale offline upload");
const restore = await call(`/v1/moments/revisions/${original.body.revision}`);
assert.deepEqual(restore, original);
verify(restore.body);
assertions.push("historical full-state revision restored and SHA verified");
const listing = await call("/v1/moments/revisions");
assert.equal(listing.status, 200);
assert.ok(listing.body.revisions.some(item => item.revision === original.body.revision));
assert.ok(listing.body.revisions.some(item => item.revision === deleted.body.revision));
assert.equal(listing.body.truncated, false);
assertions.push("historical and current immutable recovery revisions listed");
const report = { schemaVersion: 1, endpoint: endpoint.origin, startedAt, completedAt: new Date().toISOString(),
  outcome: "passed", assertions, assertionCount: assertions.length,
  initialRevision: original.body.revision, finalRevision: deleted.body.revision,
  retainedSyntheticRevisions: listing.body.revisions, currentSyntheticBookmarks: 2, currentSyntheticTombstones: 1,
  boundary: "Real isolated Worker and R2 proof; no production personal moments or physical-device sync exercised." };
const output = args.get("--output");
await fs.mkdir(path.dirname(output), { recursive: true });
await fs.writeFile(output, JSON.stringify(report, null, 2) + "\n", { mode: 0o600 });
console.log(JSON.stringify({ outcome: report.outcome, assertions: assertions.length, output, endpoint: report.endpoint }));
