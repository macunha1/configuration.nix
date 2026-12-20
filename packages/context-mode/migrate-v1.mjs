// v2's upgrader archives v1 without importing it. Read the old stores in
// SQLite snapshots (including committed WAL pages) and use v2's own writers.
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, renameSync, statSync, writeFileSync } from "node:fs";
import { dirname, isAbsolute, join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { appendEvent } from "./core/journal/append.ts";
import { resolveProject } from "./core/project/resolve.ts";
import { closeDb, metaGet, metaSet, openDb, withWrite } from "./core/store/db.ts";
import { ftsInsert } from "./core/store/fts.ts";

const [legacy, destination, ...lookupHomes] = process.argv.slice(2);
if (!legacy || !destination) throw new Error("Expected v1 and v2 data directories");
process.umask(0o077);
process.env.CONTEXT_MODE_DATA_DIR = destination;
const pathKey = path => createHash("sha256").update(path).digest("hex").slice(0, 16);

function databases(folder, home = legacy) {
  const dir = join(home, folder);
  return existsSync(dir) ? readdirSync(dir).filter(name => name.endsWith(".db")).sort() : [];
}

function read(file, fn) {
  const db = new DatabaseSync(file, { readOnly: true, timeout: 5000 });
  try {
    db.exec("BEGIN");
    fn(db);
  } finally {
    db.close();
  }
}

// v1 keyed both stores by absolute path, sometimes with a worktree suffix.
// A session may mention other directories, so require the hash to match.
const sessions = databases("sessions");
const content = databases("content");
if (!sessions.length && !content.length) process.exit(0);

// A running v1 host can keep writing after activation. Check the database
// and WAL before opening a snapshot so these writes trigger the next import.
const root = realpathSync(legacy);
mkdirSync(destination, { recursive: true });
const origin = root === realpathSync(dirname(destination)) ? "v1" : `v1-${pathKey(root)}`;
const marker = join(destination, `.${origin}-imported`);
const previous = existsSync(marker) ? JSON.parse(readFileSync(marker, "utf8")) : {};
const state = { ...previous };
const pending = [];
for (const [folder, files, migrate] of [
  ["sessions", sessions, importSessions],
  ["content", content, importContent],
]) {
  for (const name of files) {
    const file = join(legacy, folder, name);
    const key = `${origin}:${folder}:${name}`;
    const wal = statSync(file + "-wal", { throwIfNoEntry: false });
    const stamp = `${statSync(file).mtimeMs}:${wal?.mtimeMs}:${wal?.size}`;
    // Revisit markers from the original importer once. It could archive a
    // live Mac checkout because it only recognized the case-preserving hash.
    if (previous[key]?.stamp !== stamp || previous[key].archived === undefined) {
      pending.push({ file, name, key, stamp, migrate });
    }
  }
}
if (!pending.length) process.exit(0);

const needed = new Set(pending.map(({ name }) => name.slice(0, 16)));
const paths = new Map();
function remember(dir) {
  if (!dir || !isAbsolute(dir)) return;
  // Mirror v1's normalizeWorktreePath and both generations of project hashes.
  const normalized = dir.replaceAll("\\", "/").replace(/\/+$/, "") || "/";
  const keys = new Set([pathKey(dir), pathKey(normalized)]);
  if (process.platform === "darwin") keys.add(pathKey(normalized.toLowerCase()));
  for (const key of keys) {
    if (!needed.has(key) || !statSync(dir, { throwIfNoEntry: false })?.isDirectory()) continue;
    const path = realpathSync.native(dir);
    // Case-sensitive Mac volumes can hold two distinct paths with one v1 hash.
    paths.set(key, paths.has(key) && paths.get(key) !== path ? null : path);
  }
}

// Other stores supply path evidence only. Their rows and cursors stay separate.
for (const home of [legacy, ...lookupHomes]) {
  for (const name of databases("sessions", home)) {
    read(join(home, "sessions", name), db => {
      const dirs = db.prepare("SELECT project_dir FROM session_meta UNION SELECT project_dir FROM session_events");
      for (const { project_dir } of dirs.iterate()) remember(project_dir);
    });
  }
}

function projectFor(name) {
  const key = name.slice(0, 16);
  const dir = paths.get(key);
  const present = dir && statSync(dir, { throwIfNoEntry: false })?.isDirectory();
  // Resolving a missing checkout normally selects its nearest existing parent.
  // Give it a separate, visitable worktree so unrelated projects cannot see it.
  const cwd = present ? dir : join(destination, "archive", key);
  if (!present) mkdirSync(cwd, { recursive: true });
  const project = resolveProject("codex", { cwd, argv: [], env: {} });
  if (!present && project.worktree !== realpathSync(cwd)) {
    throw new Error(`Archive directory inside another project: ${key}`);
  }
  return { project, archived: !present };
}

const kinds = new Map([
  ["user_prompt", "prompt"], ["file_edit", "edit"], ["file_write", "edit"],
  ["error_tool", "toolerr"], ["index-write", "index"], ["decision", "decision"],
]);
const totals = { events: 0, sources: 0, chunks: 0 };

function importSessions(old, db, worktree, key, cursor) {
  const rows = old.prepare("SELECT *, unixepoch(created_at) * 1000 AS ts FROM session_events WHERE id > ? ORDER BY id");
  const start = db.raw.prepare("SELECT coalesce(max(seq), 0) AS seq FROM events").get().seq;
  for (const row of rows.iterate(cursor)) {
    const kind = kinds.get(row.type) ?? "cmd";
    appendEvent(db, {
      session_id: row.session_id, worktree, agent: "v1", kind, tool: row.type,
      key: null, path: kind === "edit" ? row.data : null, ok: kind === "toolerr" ? 0 : null,
      exit_code: null, bytes: Buffer.byteLength(row.data), body: row.data, turn: 0,
      sandbox_bytes: row.bytes_avoided + row.bytes_returned, returned_bytes: row.bytes_returned,
    }, row.ts);
    cursor = row.id;
    totals.events++;
  }
  // Retention uses last access. Keep original timestamps without immediately
  // expiring older history on the first v2 startup.
  db.raw.prepare("UPDATE events SET accessed_at = ? WHERE seq > ?").run(Date.now(), start);
  // These v1 records have no equivalent in v2's live turn and cost counters.
  for (const table of ["session_meta", "session_resume", "tool_calls"]) {
    metaSet(db, `${key}:${table}`, JSON.stringify(old.prepare(`SELECT * FROM ${table}`).all()));
  }
  return cursor;
}

function importContent(old, db, worktree, key, cursor) {
  const sources = old.prepare("SELECT *, unixepoch(indexed_at) * 1000 AS ts FROM sources WHERE id > ? ORDER BY id");
  const chunks = old.prepare("SELECT title, content, session_id FROM chunks WHERE source_id = ? ORDER BY rowid");
  for (const row of sources.iterate(cursor)) {
    const parts = chunks.all(row.id);
    if (parts.length !== row.chunk_count) throw new Error(`Incomplete v1 source ${key}:${row.id}`);
    const id = ftsInsert(db, {
      sessionId: parts[0]?.session_id || key, worktree, agent: "v1",
      kind: row.file_path ? "path" : "content", label: row.label, createdAt: row.ts,
    }, parts.map(({ title, content }, ord) => ({
      ord, title, text: content, bytes: Buffer.byteLength(content),
    })));
    db.raw.prepare("UPDATE sources SET accessed_ts = ? WHERE id = ?").run(Date.now(), id);
    cursor = row.id;
    totals.sources++;
    totals.chunks += parts.length;
  }
  return cursor;
}

// Commit the cursor with its rows for crash recovery. Keep it with the file
// stamp too, since removing a checkout changes the destination project key.
for (const { file, name, key, stamp, migrate } of pending) {
  const { project, archived } = projectFor(name);
  const db = await openDb(project);
  try {
    read(file, old => withWrite(db, () => {
      // An archive cursor cannot prove that the live project received any
      // rows. Its own transaction cursor makes repair and retries idempotent.
      const prior = previous[key];
      const floor = archived || prior?.archived === false ? prior?.cursor ?? 0 : 0;
      const cursor = Math.max(Number(metaGet(db, key)), floor);
      const last = migrate(old, db, project.worktree, key, cursor);
      metaSet(db, key, String(last));
      state[key] = { stamp, cursor: last, archived };
    }));
  } finally {
    closeDb(db);
  }
}
const temp = `${marker}.${process.pid}`;
writeFileSync(temp, JSON.stringify(state));
renameSync(temp, marker);
console.log("Context Mode v1 import", totals);
