import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";

const root = realpathSync(mkdtempSync(join(tmpdir(), "context-mode-migration-")));
process.on("exit", () => rmSync(root, { recursive: true, force: true }));
const v1 = join(root, "legacy storage");
const v2 = join(v1, "v2");
const project = join(root, "checkout");
const cwd = join(project, "subdirectory");
const key = path => createHash("sha256").update(path).digest("hex").slice(0, 16);
const migrate = (from = v1, ...lookups) => spawnSync(process.argv[2], [from, v2, ...lookups], { encoding: "utf8" });

assert.equal(migrate().status, 0);
assert(!existsSync(v1));
for (const dir of [cwd, join(project, ".git"), join(v1, "sessions"), join(v1, "content")]) {
  mkdirSync(dir, { recursive: true });
}
writeFileSync(join(project, ".git/HEAD"), "ref: refs/heads/main\n");

// Leave the v1 writer open. The importer must see committed WAL records.
const sessions = new DatabaseSync(join(v1, "sessions", key(cwd) + ".db"));
sessions.exec(`
  PRAGMA journal_mode=WAL;
  CREATE TABLE session_meta(project_dir);
  CREATE TABLE session_resume(snapshot);
  CREATE TABLE tool_calls(tool);
  CREATE TABLE session_events(id INTEGER PRIMARY KEY, session_id, project_dir, type, data,
    created_at DEFAULT '2020-01-01 00:00:00', bytes_avoided DEFAULT 0, bytes_returned DEFAULT 0);
  INSERT INTO session_resume VALUES ('snapshot');
`);
sessions.prepare("INSERT INTO session_meta VALUES (?)").run(cwd);
const prompt = sessions.prepare("INSERT INTO session_events (session_id, project_dir, type, data) VALUES ('sid', ?, 'user_prompt', ?)");
prompt.run(cwd, "previous prompt");

const content = new DatabaseSync(join(v1, "content", key(cwd) + ".db"));
content.exec(`
  CREATE TABLE sources(id INTEGER PRIMARY KEY, label, indexed_at, file_path, chunk_count);
  CREATE TABLE chunks(source_id, title, content, session_id);
  INSERT INTO sources VALUES (1, 'guide', '2020-01-01 00:00:00', NULL, 1);
  INSERT INTO sources VALUES (2, 'reference', '2020-01-02 00:00:00', NULL, 1);
  INSERT INTO chunks VALUES (1, 'Title', 'needle', '');
`);

// Incomplete input rolls back the whole content file. A retry also sees
// the extra event without duplicating the previously committed prompt.
assert.match(migrate().stderr, /Incomplete v1 source/);
assert(!existsSync(join(v2, ".v1-imported")));
content.exec("INSERT INTO chunks VALUES (2, 'Title', 'second', '')");
const retry = migrate();
assert.equal(retry.status, 0, retry.stderr);
assert.equal(migrate().stdout, "");
prompt.run(cwd, "later prompt");
assert.match(migrate().stdout, /events: 1, sources: 0/);

// The same project key and event id can occur in a second v1 store.
const fallback = join(root, "agent");
mkdirSync(join(fallback, "sessions"), { recursive: true });
const secondary = join(fallback, "sessions", key(cwd) + ".db");
sessions.prepare("VACUUM INTO ?").run(secondary);
const other = new DatabaseSync(secondary);
other.exec("DELETE FROM session_events WHERE id > 1; UPDATE session_events SET type='decision', data='other event'");
other.close();
assert.match(migrate(fallback).stdout, /events: 1/);
const db = new DatabaseSync(join(v2, "projects", key(join(project, ".git")), "context.db"), { readOnly: true });
const first = sql => Object.values(db.prepare(sql).get())[0];
assert.equal(first("SELECT count(*) FROM events WHERE kind = 'prompt' AND created_at = 1577836800000 AND accessed_at > created_at"), 2);
assert.equal(first("SELECT worktree FROM events"), project);
assert.equal(first("SELECT value FROM meta WHERE key LIKE 'v1:%:session_resume'"), '[{"snapshot":"snapshot"}]');
assert.equal(first("SELECT count(*) FROM events WHERE kind = 'decision' AND body = 'other event'"), 1);
assert.equal(first("SELECT count(*) FROM sources"), 2);
assert.equal(first("SELECT count(*) FROM chunks WHERE chunks MATCH 'needle'"), 1);
assert.equal(first("SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH 'eedl'"), 1);
assert.equal(first("PRAGMA integrity_check"), "ok");
assert.equal(sessions.prepare("SELECT count(*) AS n FROM session_events").get().n, 2);

// Older Claude installations split content and sessions across two homes.
// Simulate a first import that archived the content and recorded a full cursor.
const split = join(root, "content only");
const nested = join(project, "MixedCase");
mkdirSync(nested);
sessions.prepare("INSERT INTO session_meta VALUES (?)").run(nested + "///");
const hash = key(process.platform === "darwin" ? nested.toLowerCase() : nested);
mkdirSync(join(split, "content"), { recursive: true });
content.prepare("VACUUM INTO ?").run(join(split, "content", hash + ".db"));
assert.match(migrate(split).stdout, /events: 0, sources: 2/);
assert(existsSync(join(v2, "archive", hash)));
const marker = join(v2, `.v1-${key(split)}-imported`);
const original = JSON.parse(readFileSync(marker, "utf8"));
for (const entry of Object.values(original)) delete entry.archived;
writeFileSync(marker, JSON.stringify(original));
assert.match(migrate(split, v1).stdout, /events: 0, sources: 2/);
assert.equal(first("SELECT count(*) FROM sources"), 4);
// An interrupted marker update must not repeat the repair.
writeFileSync(marker, JSON.stringify(original));
assert.match(migrate(split, v1).stdout, /events: 0, sources: 0/);
assert.equal(migrate(split, v1).stdout, "");
assert.equal(first("SELECT count(*) FROM sources"), 4);

renameSync(project, project + "-moved");
prompt.run(cwd, "after move");
assert.match(migrate().stdout, /events: 1, sources: 0/);
assert(existsSync(join(v2, "archive", key(cwd))));
for (const handle of [db, sessions, content]) handle.close();
