// Recover moments from an earlier revision of the deployed Worker, using only its API.
//
//   node restore.mjs --connection ~/cue-moments.json            # list revisions
//   node restore.mjs --connection ~/cue-moments.json --revision <sha256> [--dry-run]
//
// --connection is the provisioning JSON ({"endpoint", "token"}), owner-only (chmod 600).
// Restoring only adds: every moment in that revision that the current state lacks comes
// back. A deleted moment returns under a new ID, because tombstones never expire (a device
// holding one would delete it again). Moments already present at the same media and second
// are skipped. Devices pick the result up on their next sync.
import fs from "node:fs/promises";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";

const second = bookmark => `${bookmark.videoIdentifier}\u0000${Math.round(bookmark.timestamp)}`;

export function restoredBookmarks(current, revision) {
  const present = new Set(current.bookmarks.map(second));
  const known = new Set(current.bookmarks.map(bookmark => bookmark.id.toLowerCase()));
  const tombstoned = new Set(current.deletedIDs.map(id => id.toLowerCase()));
  const added = [];
  for (const bookmark of revision.bookmarks) {
    const id = bookmark.id.toLowerCase();
    if (known.has(id) || present.has(second(bookmark))) continue;
    added.push({ id: tombstoned.has(id) ? randomUUID() : bookmark.id, videoIdentifier: bookmark.videoIdentifier,
      timestamp: bookmark.timestamp, createdAt: bookmark.createdAt });
    present.add(second(bookmark));
  }
  return added;
}

async function main(argv) {
  const args = new Map();
  for (let index = 0; index < argv.length; index++) {
    if (argv[index] === "--dry-run") args.set("--dry-run", true);
    else args.set(argv[index], argv[++index]);
  }
  const path = args.get("--connection");
  if (!path) throw new Error("--connection <provisioning json> is required");
  const stat = await fs.stat(path);
  if ((stat.mode & 0o077) !== 0) throw new Error(`${path} must be owner-only (chmod 600)`);
  const { endpoint, token } = JSON.parse(await fs.readFile(path, "utf8"));
  const root = new URL(endpoint);
  if (root.protocol !== "https:" && root.hostname !== "127.0.0.1") throw new Error("endpoint must be https");
  const call = async (route, body) => {
    const response = await fetch(new URL(route, root), { method: body ? "POST" : "GET",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      ...(body ? { body: JSON.stringify(body) } : {}) });
    const text = await response.text();
    let payload = null;
    try { payload = JSON.parse(text); } catch { /* e.g. an HTML error page from the edge */ }
    if (!response.ok || payload === null) throw new Error(`${route}: HTTP ${response.status} ${payload?.error ?? ""}`.trim());
    return payload;
  };

  const target = args.get("--revision");
  if (!target) {
    let cursor = null;
    const revisions = [];
    do {
      const page = await call(`/v1/moments/revisions${cursor ? `?cursor=${encodeURIComponent(cursor)}` : ""}`);
      revisions.push(...page.revisions);
      cursor = page.cursor;
    } while (cursor);
    revisions.sort((a, b) => a.backedUpAt.localeCompare(b.backedUpAt));
    for (const revision of revisions) console.log(`${revision.backedUpAt}  ${revision.revision}  ${revision.byteSize} bytes`);
    return;
  }
  if (!/^[0-9a-f]{64}$/.test(target)) throw new Error("--revision must be a 64-character sha256");
  const [current, revision] = await Promise.all([call("/v1/moments"), call(`/v1/moments/revisions/${target}`)]);
  const added = restoredBookmarks(current, revision);
  console.log(`${added.length} of ${revision.bookmarks.length} moments in that revision are missing now.`);
  if (added.length === 0 || args.get("--dry-run")) return;
  const result = await call("/v1/moments/sync", { schemaVersion: 1, bookmarks: added, deletedIDs: [] });
  console.log(`Restored. Server now has ${result.bookmarks.length} moments (revision ${result.revision.slice(0, 12)}).`);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2)).catch(error => { console.error(error.message); process.exit(1); });
}
