// Private saved-moment sync. This Worker never serves or modifies media objects.
export const LIMITS = Object.freeze({ bodyBytes: 4 * 1024 * 1024, bookmarks: 10000,
  deletedIDs: 50000, identifierBytes: 1024, attempts: 8, progressEntries: 5000, notes: 10000, noteLength: 120,
  devices: 20, listeningBytes: 512 * 1024 });
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const HASH = /^[0-9a-f]{64}$/;
const encoder = new TextEncoder();
const empty = () => ({ schemaVersion: 1, bookmarks: [], deletedIDs: [] });

class APIError extends Error {
  constructor(status, code) { super(code); this.status = status; this.code = code; }
}
function fail(status, code) { throw new APIError(status, code); }
function record(value) { return value !== null && typeof value === "object" && !Array.isArray(value); }
function id(value) {
  if (typeof value !== "string" || !UUID.test(value)) fail(400, "invalid_bookmark_id");
  return value.toLowerCase();
}
function sameBookmark(a, b) {
  return a.videoIdentifier === b.videoIdentifier && a.timestamp === b.timestamp && a.createdAt === b.createdAt;
}

export function normalizeDocument(value) {
  if (!record(value) || value.schemaVersion !== 1 || !Array.isArray(value.bookmarks) ||
      !Array.isArray(value.deletedIDs)) fail(400, "invalid_document");
  if (value.bookmarks.length > LIMITS.bookmarks || value.deletedIDs.length > LIMITS.deletedIDs)
    fail(413, "library_limit_exceeded");
  const deleted = new Set(value.deletedIDs.map(id));
  const bookmarks = new Map();
  for (const entry of value.bookmarks) {
    if (!record(entry)) fail(400, "invalid_bookmark");
    const key = id(entry.id);
    if (typeof entry.videoIdentifier !== "string" || entry.videoIdentifier.length === 0 ||
        encoder.encode(entry.videoIdentifier).length > LIMITS.identifierBytes || /[\u0000-\u001f]/.test(entry.videoIdentifier) ||
        typeof entry.timestamp !== "number" || !Number.isFinite(entry.timestamp) || entry.timestamp < 0 ||
        entry.timestamp > Number.MAX_SAFE_INTEGER || typeof entry.createdAt !== "number" ||
        !Number.isFinite(entry.createdAt) || Math.abs(entry.createdAt) > Number.MAX_SAFE_INTEGER)
      fail(400, "invalid_bookmark");
    const item = { id: key, videoIdentifier: entry.videoIdentifier, timestamp: entry.timestamp, createdAt: entry.createdAt };
    const previous = bookmarks.get(key);
    if (previous && !sameBookmark(previous, item)) fail(409, "bookmark_id_conflict");
    bookmarks.set(key, item);
  }
  for (const key of deleted) bookmarks.delete(key);
  const result = { schemaVersion: 1,
    bookmarks: [...bookmarks.values()].sort((a, b) => a.id < b.id ? -1 : a.id > b.id ? 1 : 0),
    deletedIDs: [...deleted].sort() };
  if (encoder.encode(JSON.stringify(result)).length > LIMITS.bodyBytes) fail(413, "library_limit_exceeded");
  return result;
}

export function mergeDocuments(left, right) {
  const deleted = new Set([...left.deletedIDs, ...right.deletedIDs]);
  const items = new Map();
  for (const entry of [...left.bookmarks, ...right.bookmarks]) {
    if (deleted.has(entry.id)) continue; // A permanent tombstone always wins.
    const previous = items.get(entry.id);
    if (previous && !sameBookmark(previous, entry)) fail(409, "bookmark_id_conflict");
    items.set(entry.id, entry);
  }
  return normalizeDocument({ schemaVersion: 1, bookmarks: [...items.values()], deletedIDs: [...deleted] });
}

export async function sha256(value) {
  const bytes = typeof value === "string" ? encoder.encode(value) : value;
  return [...new Uint8Array(await crypto.subtle.digest("SHA-256", bytes))]
    .map(byte => byte.toString(16).padStart(2, "0")).join("");
}
function response(payload, status = 200, headers = {}) {
  return new Response(JSON.stringify(payload), { status, headers: {
    "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store",
    "X-Content-Type-Options": "nosniff", ...headers } });
}
async function authenticate(request, env) {
  if (!HASH.test(env.MOMENTS_TOKEN_SHA256 || "")) fail(503, "service_not_configured");
  const match = /^Bearer ([A-Za-z0-9_-]{43,128})$/.exec(request.headers.get("Authorization") || "");
  if (!match) fail(401, "unauthorized");
  const actual = await sha256(match[1]);
  let difference = 0;
  for (let n = 0; n < 64; n++) difference |= actual.charCodeAt(n) ^ env.MOMENTS_TOKEN_SHA256.charCodeAt(n);
  if (difference !== 0) fail(401, "unauthorized");
}
function prefix(env) {
  if (!/^[a-z0-9][a-z0-9-]{0,63}$/.test(env.MOMENTS_LIBRARY || "")) fail(503, "service_not_configured");
  return `moments/${env.MOMENTS_LIBRARY}/`;
}
async function readJSON(request) {
  if (!/^application\/json(?:\s*;|$)/i.test(request.headers.get("Content-Type") || ""))
    fail(415, "json_required");
  if (request.headers.has("Content-Encoding") && request.headers.get("Content-Encoding") !== "identity")
    fail(415, "unsupported_content_encoding");
  const length = request.headers.get("Content-Length");
  if (length !== null && (!/^\d+$/.test(length) || Number(length) > LIMITS.bodyBytes)) fail(413, "request_too_large");
  if (!request.body) fail(400, "invalid_json");
  const reader = request.body.getReader();
  const blocks = [];
  let bytes = 0;
  while (true) {
    const { value, done } = await reader.read();
    if (done) break;
    bytes += value.byteLength;
    if (bytes > LIMITS.bodyBytes) { await reader.cancel(); fail(413, "request_too_large"); }
    blocks.push(value);
  }
  const payload = new Uint8Array(bytes);
  let offset = 0;
  for (const block of blocks) { payload.set(block, offset); offset += block.byteLength; }
  let parsed;
  try { parsed = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(payload)); }
  catch { fail(400, "invalid_json"); }
  return parsed;
}
async function readRequest(request) { return normalizeDocument(await readJSON(request)); }

// Resume positions: {schemaVersion: 1, entries: {mediaKey: {position, updatedAt}}}.
// The newest updatedAt (Unix seconds) wins per key; a tie keeps the further position.
export function normalizeProgress(value) {
  if (!record(value) || value.schemaVersion !== 1 || !record(value.entries)) fail(400, "invalid_progress");
  const keys = Object.keys(value.entries);
  if (keys.length > LIMITS.progressEntries) fail(413, "library_limit_exceeded");
  const entries = [];
  for (const key of keys) {
    const entry = value.entries[key];
    if (key.length === 0 || encoder.encode(key).length > LIMITS.identifierBytes || /[\u0000-\u001f]/.test(key) ||
        !record(entry) || Object.keys(entry).length !== 2 ||
        typeof entry.position !== "number" || !Number.isFinite(entry.position) || entry.position < 0 ||
        entry.position > Number.MAX_SAFE_INTEGER || typeof entry.updatedAt !== "number" ||
        !Number.isFinite(entry.updatedAt) || Math.abs(entry.updatedAt) > Number.MAX_SAFE_INTEGER)
      fail(400, "invalid_progress");
    entries.push([key, { position: entry.position, updatedAt: entry.updatedAt }]);
  }
  entries.sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0);
  return { schemaVersion: 1, entries: Object.fromEntries(entries) };
}

export function mergeProgress(left, right) {
  const merged = new Map(Object.entries(left.entries));
  for (const [key, entry] of Object.entries(right.entries)) {
    const current = merged.get(key);
    if (!current || entry.updatedAt > current.updatedAt ||
        (entry.updatedAt === current.updatedAt && entry.position > current.position)) merged.set(key, entry);
  }
  let keys = [...merged.keys()];
  if (keys.length > LIMITS.progressEntries)
    keys = keys.sort((a, b) => merged.get(b).updatedAt - merged.get(a).updatedAt).slice(0, LIMITS.progressEntries);
  return normalizeProgress({ schemaVersion: 1, entries: Object.fromEntries(keys.map(key => [key, merged.get(key)])) });
}

// Moment names: {schemaVersion: 1, notes: {momentUUID: {text, updatedAt}}}. Kept apart from
// the moment records so app versions that don't know names keep syncing. Newest updatedAt
// wins per moment; a tie keeps the larger text; an empty text clears a name.
export function normalizeNotes(value) {
  if (!record(value) || value.schemaVersion !== 1 || !record(value.notes)) fail(400, "invalid_notes");
  const keys = Object.keys(value.notes);
  if (keys.length > LIMITS.notes) fail(413, "library_limit_exceeded");
  const entries = [];
  for (const key of keys) {
    const entry = value.notes[key];
    if (!record(entry) || Object.keys(entry).length !== 2 || typeof entry.text !== "string" ||
        entry.text.length > LIMITS.noteLength || /[\u0000-\u001f]/.test(entry.text) ||
        typeof entry.updatedAt !== "number" || !Number.isFinite(entry.updatedAt) ||
        Math.abs(entry.updatedAt) > Number.MAX_SAFE_INTEGER) fail(400, "invalid_notes");
    entries.push([id(key).toUpperCase(), { text: entry.text, updatedAt: entry.updatedAt }]);
  }
  entries.sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0);
  return { schemaVersion: 1, notes: Object.fromEntries(entries) };
}

export function mergeNotes(left, right) {
  const merged = new Map(Object.entries(left.notes));
  for (const [key, entry] of Object.entries(right.notes)) {
    const current = merged.get(key);
    if (!current || entry.updatedAt > current.updatedAt ||
        (entry.updatedAt === current.updatedAt && entry.text > current.text)) merged.set(key, entry);
  }
  let keys = [...merged.keys()];
  if (keys.length > LIMITS.notes)
    keys = keys.sort((a, b) => merged.get(b).updatedAt - merged.get(a).updatedAt).slice(0, LIMITS.notes);
  return normalizeNotes({ schemaVersion: 1, notes: Object.fromEntries(keys.map(key => [key, merged.get(key)])) });
}

// Listening logs: {schemaVersion: 1, devices: {deviceUUID: {updatedAt, days: {"yyyy-MM-dd":
// {mixKey: seconds}}, titles: {mixKey: title}}}}. Each device replaces only its own entry
// (newest updatedAt wins), so devices never conflict.
function deviceLog(entry) {
  if (!record(entry) || Object.keys(entry).sort().join(",") !== "days,titles,updatedAt" ||
      !record(entry.days) || !record(entry.titles) || typeof entry.updatedAt !== "number" ||
      !Number.isFinite(entry.updatedAt) || Math.abs(entry.updatedAt) > Number.MAX_SAFE_INTEGER) fail(400, "invalid_listening");
  for (const [day, mixes] of Object.entries(entry.days)) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || !record(mixes)) fail(400, "invalid_listening");
    for (const [key, seconds] of Object.entries(mixes)) {
      if (!key || encoder.encode(key).length > 1024 || typeof seconds !== "number" || !Number.isFinite(seconds) ||
          seconds < 0 || seconds > 86400) fail(400, "invalid_listening");
    }
  }
  for (const [key, title] of Object.entries(entry.titles)) {
    if (typeof title !== "string" || encoder.encode(title).length > 1024 || !key || encoder.encode(key).length > 1024) fail(400, "invalid_listening");
  }
  return { updatedAt: entry.updatedAt, days: entry.days, titles: entry.titles };
}

export function normalizeListening(value) {
  if (!record(value) || value.schemaVersion !== 1 || !record(value.devices)) fail(400, "invalid_listening");
  const keys = Object.keys(value.devices);
  if (keys.length > LIMITS.devices) fail(413, "library_limit_exceeded");
  const entries = keys.map(key => [id(key).toUpperCase(), deviceLog(value.devices[key])])
    .sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0);
  return { schemaVersion: 1, devices: Object.fromEntries(entries) };
}

export function mergeListening(left, right) {
  const devices = new Map(Object.entries(left.devices));
  for (const [key, entry] of Object.entries(right.devices)) {
    const current = devices.get(key);
    if (!current || entry.updatedAt > current.updatedAt) devices.set(key, entry);
  }
  // Keep the most recently updated devices that fit: reinstalls and retired devices leave
  // entries behind, and a full map must never lock out the devices still in use.
  const newestFirst = [...devices.entries()].sort(([, a], [, b]) => b.updatedAt - a.updatedAt);
  let kept = newestFirst.slice(0, LIMITS.devices);
  let merged = normalizeListening({ schemaVersion: 1, devices: Object.fromEntries(kept) });
  while (kept.length > 1 && encoder.encode(JSON.stringify(merged)).length > LIMITS.listeningBytes) {
    kept = kept.slice(0, -1);
    merged = normalizeListening({ schemaVersion: 1, devices: Object.fromEntries(kept) });
  }
  if (encoder.encode(JSON.stringify(merged)).length > LIMITS.listeningBytes) fail(413, "library_limit_exceeded");
  return merged;
}

/// One conditional-write loop for the small newest-wins maps (progress, notes).
async function syncMap(bucket, key, incoming, empty, normalize, merge, rebuildable = false) {
  for (let attempt = 0; attempt < LIMITS.attempts; attempt++) {
    const object = await bucket.get(key);
    let current = empty;
    if (object) {
      try { current = normalize(JSON.parse(await object.text())); }
      // Listening is rebuilt by every device on each sync, so a bad stored copy restarts empty.
      catch { if (!rebuildable) fail(503, "stored_state_invalid"); current = empty; }
    }
    const merged = merge(current, incoming);
    const body = JSON.stringify(merged);
    if (object && body === JSON.stringify(current)) return merged;
    const saved = await bucket.put(key, body, {
      onlyIf: new Headers(object ? { "If-Match": object.httpEtag } : { "If-None-Match": "*" }),
      sha256: await sha256(body), httpMetadata: { contentType: "application/json", cacheControl: "private, no-store" } });
    if (saved) return merged;
  }
  fail(503, "sync_busy_retry");
}

async function syncProgress(bucket, base, incoming) {
  const key = `${base}progress.json`;
  for (let attempt = 0; attempt < LIMITS.attempts; attempt++) {
    const object = await bucket.get(key);
    let current = { schemaVersion: 1, entries: {} };
    if (object) {
      try { current = normalizeProgress(JSON.parse(await object.text())); }
      catch { fail(503, "stored_state_invalid"); }
    }
    const merged = mergeProgress(current, incoming);
    const body = JSON.stringify(merged);
    if (object && body === JSON.stringify(current)) return merged;
    const saved = await bucket.put(key, body, {
      onlyIf: new Headers(object ? { "If-Match": object.httpEtag } : { "If-None-Match": "*" }),
      sha256: await sha256(body), httpMetadata: { contentType: "application/json", cacheControl: "private, no-store" } });
    if (saved) return merged;
    // Another device saved in between: re-read, merge again, never overwrite a newer position.
  }
  fail(503, "sync_busy_retry");
}

// Revisions hash only the canonical document. The envelope records when that
// exact state was first backed up; retries and concurrent identical saves reuse it.
async function readEnvelope(object, expectedRevision = null) {
  if (object.size > LIMITS.bodyBytes + 256) fail(503, "stored_state_invalid");
  let raw, text, document;
  try { text = await object.text(); raw = JSON.parse(text); document = normalizeDocument(raw); }
  catch { fail(503, "stored_state_invalid"); }
  const revision = await sha256(JSON.stringify(document));
  if (!HASH.test(raw.revision || "") || raw.revision !== revision ||
      (expectedRevision !== null && revision !== expectedRevision) ||
      typeof raw.backedUpAt !== "string" || !Number.isFinite(Date.parse(raw.backedUpAt)))
    fail(503, "stored_state_invalid");
  const envelope = { ...document, revision, backedUpAt: raw.backedUpAt };
  if (text !== JSON.stringify(envelope) || encoder.encode(text).length !== object.size)
    fail(503, "stored_state_invalid");
  return envelope;
}
async function verifyRevision(bucket, key, document, revision) {
  const object = await bucket.get(key);
  if (!object) fail(503, "backup_verification_failed");
  const envelope = await readEnvelope(object, revision);
  if (JSON.stringify(normalizeDocument(envelope)) !== JSON.stringify(document)) fail(503, "backup_verification_failed");
  // Readback checks the full stored body and canonical state, not object metadata.
  if (encoder.encode(JSON.stringify(envelope)).length !== object.size) fail(503, "backup_verification_failed");
  return envelope;
}
async function ensureRevision(bucket, base, document) {
  const revision = await sha256(JSON.stringify(document));
  const key = `${base}revisions/${revision}.json`;
  const existing = await bucket.get(key);
  if (existing) {
    const envelope = await readEnvelope(existing, revision);
    if (JSON.stringify(normalizeDocument(envelope)) !== JSON.stringify(document)) fail(503, "backup_verification_failed");
    return envelope;
  }
  const envelope = { ...document, revision, backedUpAt: new Date().toISOString() };
  const body = JSON.stringify(envelope);
  await bucket.put(key, body, { onlyIf: new Headers({ "If-None-Match": "*" }),
    sha256: await sha256(body), httpMetadata: { contentType: "application/json", cacheControl: "private, no-store" },
    customMetadata: { revision, backedUpAt: envelope.backedUpAt } });
  // A concurrent identical writer may have won conditional create. Its complete
  // stored envelope is authoritative; an existing revision is never overwritten.
  return verifyRevision(bucket, key, document, revision);
}
async function sync(bucket, base, incoming) {
  for (let attempt = 0; attempt < LIMITS.attempts; attempt++) {
    const currentObject = await bucket.get(`${base}current.json`);
    const current = currentObject ? await readEnvelope(currentObject) : null;
    const merged = mergeDocuments(current ? normalizeDocument(current) : empty(), incoming);
    const envelope = await ensureRevision(bucket, base, merged);
    if (current?.revision === envelope.revision) return envelope;
    const body = JSON.stringify(envelope);
    const saved = await bucket.put(`${base}current.json`, body, {
      onlyIf: new Headers(currentObject ? { "If-Match": currentObject.httpEtag } : { "If-None-Match": "*" }),
      sha256: await sha256(body), httpMetadata: { contentType: "application/json", cacheControl: "private, no-store" },
      customMetadata: { revision: envelope.revision } });
    if (saved) return envelope;
    // Strongly consistent R2 reads now see the competing save. Union and retry;
    // never replace it with a stale client snapshot or silently discard a delete.
  }
  fail(503, "sync_busy_retry");
}

export default {
  async fetch(request, env) {
    try {
      await authenticate(request, env);
      const base = prefix(env);
      const bucket = env.MOMENTS_BUCKET;
      if (!bucket) fail(503, "service_not_configured");
      const url = new URL(request.url);
      if (url.pathname === "/v1/moments/sync" && request.method === "POST")
        return response(await sync(bucket, base, await readRequest(request)));
      if (url.pathname === "/v1/listening/sync" && request.method === "POST")
        return response(await syncMap(bucket, `${base}listening.json`, normalizeListening(await readJSON(request)),
          { schemaVersion: 1, devices: {} }, normalizeListening, mergeListening, true));
      if (url.pathname === "/v1/notes/sync" && request.method === "POST")
        return response(await syncMap(bucket, `${base}notes.json`, normalizeNotes(await readJSON(request)),
          { schemaVersion: 1, notes: {} }, normalizeNotes, mergeNotes));
      if (url.pathname === "/v1/progress/sync" && request.method === "POST")
        return response(await syncProgress(bucket, base, normalizeProgress(await readJSON(request))));
      if (url.pathname === "/v1/moments" && request.method === "GET") {
        const object = await bucket.get(`${base}current.json`);
        if (!object) return response({ ...empty(), revision: null, backedUpAt: null });
        const state = await readEnvelope(object);
        await verifyRevision(bucket, `${base}revisions/${state.revision}.json`, normalizeDocument(state), state.revision);
        return response(state);
      }
      if (url.pathname === "/v1/moments/revisions" && request.method === "GET") {
        const cursor = url.searchParams.get("cursor");
        if (cursor && cursor.length > 4096) fail(400, "invalid_cursor");
        const result = await bucket.list({ prefix: `${base}revisions/`, limit: 100,
          include: ["customMetadata"], ...(cursor ? { cursor } : {}) });
        return response({ revisions: result.objects.map(object => ({
          revision: object.key.slice(`${base}revisions/`.length, -5),
          backedUpAt: object.customMetadata?.backedUpAt || object.uploaded.toISOString(), byteSize: object.size })),
          truncated: result.truncated, cursor: result.truncated ? result.cursor : null });
      }
      const revision = /^\/v1\/moments\/revisions\/([0-9a-f]{64})$/.exec(url.pathname)?.[1];
      if (revision && request.method === "GET") {
        const object = await bucket.get(`${base}revisions/${revision}.json`);
        if (!object) fail(404, "revision_not_found");
        return response(await readEnvelope(object, revision));
      }
      fail(404, "not_found");
    } catch (error) {
      // Never log request bodies, personal identifiers, credentials, or provider
      // error text. Clients retain their durable pending state for every failure.
      const known = error instanceof APIError;
      return response({ error: known ? error.code : "storage_unavailable" }, known ? error.status : 503,
        (known && error.status === 401) ? { "WWW-Authenticate": "Bearer" } : {});
    }
  }
};
