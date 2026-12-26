---
name: sqlite-work-tracking
description: Use for love-statesync work status, progress, outstanding tasks, priorities, blockers, decisions, or handoffs; consult the project's SQLite tracker.
---

# SQLite work tracking

Use this skill when planning or implementing multi-step work, recording requirements
or decisions, reviewing outstanding work, or resuming a task across sessions. Also
use it for questions about project or feature progress, remaining work, next steps,
blockers, or what was completed, even when the user does not mention SQLite or
asks the question as a follow-up to a Graphify query.
Keep durable tracking in the project's SQLite database through SQLite MCP,
not the assistant's session database or an additional Markdown backlog.
Do not populate a speculative backlog merely because this skill is loaded.

For progress questions, inspect the project tracker first and use its recorded
tasks, dependencies, and evidence to answer. Use Graphify, source code, roadmap
documents, and tests as complementary context to verify or qualify those records;
none replaces the tracker. If there are no open items, report that as a tracker
result, not proof the project is complete. A status question alone does not
authorize adding or changing tracked work; keep the lookup read-only unless the
user requests tracking changes or the active work requires a handoff update.

## Connect and inspect

1. Discover the configured SQLite MCP tools. Call `db_info` and confirm the
   database belongs to the intended repository. The current local server is
   `love-statesync-sqlite`, targeting `C:\Git\love-statesync\database.db`;
   verify rather than assuming these names and paths on another machine.
2. Use `list_tables` and `get_table_schema` to inspect existing tracking data,
   especially `todos` and any dependency tables, before writing. If the
   connection needs configuration, use the sibling
   [SQLite MCP setup skill](../sqlite-mcp-setup/SKILL.md).
3. Prefer `query` over `read_records` for reading data, especially from tables
   that may contain many rows: SQL can filter, select only needed columns, and
   paginate with `LIMIT` and `OFFSET`. Use `read_records` only when an
   unfiltered record read is appropriate and its result is known to be small.
   Use `query` with bound `values` for user-provided text. Issue one SQL
   statement per call: this server does not promise multi-statement script
   execution. Check tool errors, including `isError` and error text. Never
   claim a write succeeded until a read-back confirms it.
4. Preserve unrelated tables and records. Do not drop, clear, or silently migrate
   incompatible tracking tables. Report a schema conflict and ask before migration.
   Do not store credentials, private payloads, or unnecessary personal data.

## Reuse existing todos

If the project database contains `todos`, use it as the authoritative task list
instead of creating duplicate task records in `work_items`. Inspect its columns,
constraints, status values, and related tables; do not assume it matches the
assistant's session-only `todos` table. Preserve its IDs and established workflow.
Adapt task updates and ready-work queries below to the actual schema.

Keep requirements, decisions, questions, and risks in their existing project
tables when available. If `work_items` is needed for these non-task records,
reference related todos by table name and ID in their details or evidence.
Do not insert todo IDs into `work_links`, whose endpoints reference `work_items`.
Reuse existing task dependency tables rather than inventing a parallel task graph.
Ask before adding schema for structured cross-table relationships.

If a user reports an existing `todos` table but SQLite MCP cannot find it,
verify the selected database and report the mismatch before initializing
tracking. Do not copy session-only todos or create a replacement table to
conceal a wrong connection.

## Initialize tracking when needed

Creating these tracking tables is part of an explicit request to start tracking.
If compatible tables already exist, reuse them. Run each statement separately.
The schema and SQL examples below are a fallback for projects without an existing
tracking schema; when `todos` exists, keep tasks there as described above.
Enable foreign keys with `PRAGMA foreign_keys = ON` on the active connection and
verify `PRAGMA foreign_keys` returns `1`; repeat after reconnecting.

```sql
CREATE TABLE IF NOT EXISTS work_items (
    id TEXT PRIMARY KEY NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN (
        'task', 'requirement', 'decision', 'question', 'risk'
    )),
    title TEXT NOT NULL,
    details TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN (
        'proposed', 'open', 'accepted', 'in_progress', 'blocked',
        'done', 'verified', 'resolved', 'rejected', 'superseded', 'cancelled'
    )),
    priority INTEGER NOT NULL DEFAULT 2 CHECK (priority BETWEEN 0 AND 3),
    source TEXT NOT NULL,
    acceptance TEXT NOT NULL DEFAULT '',
    outcome TEXT NOT NULL DEFAULT '',
    evidence TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    updated_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);
```

```sql
CREATE TABLE IF NOT EXISTS work_links (
    item_id TEXT NOT NULL REFERENCES work_items(id),
    relation TEXT NOT NULL CHECK (relation IN (
        'depends_on', 'implements', 'informs', 'supersedes', 'relates_to'
    )),
    target_id TEXT NOT NULL REFERENCES work_items(id),
    PRIMARY KEY (item_id, relation, target_id),
    CHECK (item_id <> target_id)
);
```

Use stable, descriptive IDs such as `task-schema-roundtrip`,
`req-schema-compatibility`, or `decision-message-format`.
Priority `0` is urgent, `1` high, `2` normal, and `3` low.
`source` identifies the user request, document section, issue, or observed failure;
mark assistant suggestions as proposals rather than user requirements.
`acceptance` holds measurable completion criteria. `outcome` records rationale,
answers, blockers, or dispositions; `evidence` records actual verification and
references, not an assertion that something was checked.

## Record and maintain

- Read existing items and search relevant titles, details, and sources before
  inserting; update or link an existing item rather than duplicating it.
- Capture only actionable work and relevant explicit requirements. Separate
  required behavior from proposals, assumptions, and unresolved questions.
- Tasks move from `open` to `in_progress`, then `done`; use `blocked` with a
  concrete reason and unblocking action, or `cancelled` with a reason.
- Requirements start `proposed` unless established by an authoritative source.
  Use `accepted` for established requirements, and `verified` only after their
  acceptance criteria are demonstrated. Use `rejected` or `superseded` with reasons.
- Decisions use `proposed`, `accepted`, `rejected`, or `superseded`. Record the
  chosen option, alternatives, rationale, and authority in the details/outcome.
  Never invent user approval. Preserve accepted decisions when they change:
  insert the replacement, link it with `supersedes`, and mark the original
  `superseded` after verifying the replacement and link.
- Questions and risks use `open`, `blocked`, or `resolved`. Record the answer
  or mitigation and evidence before resolving them.
- Create both endpoints before a link. A task `implements` a requirement;
  an item `depends_on` its prerequisite; a decision `informs` affected work;
  a replacement `supersedes` its predecessor. Use `relates_to` for other context.
  Check for dependency cycles before inserting a `depends_on` link.
- Update `updated_at` explicitly on every item edit. Re-read before editing;
  if another session changed the record, reconcile rather than overwriting it.
  Individual MCP calls are not an atomic multi-step transaction. Verify each
  write, and report/reconcile incomplete sequences instead of claiming success.
- Record tests only after running them, with command, result, relevant revision,
  and limitations. Do not mark work done or requirements verified based on plans.
  Reopen affected records when later evidence invalidates completion.

Use bound parameters for inserts and edits. For example, pass the values
separately to `query` when completing an existing task:

```sql
UPDATE work_items
SET status = 'done', outcome = ?, evidence = ?,
    updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
WHERE id = ? AND kind = 'task' AND status = 'in_progress'
  AND updated_at = ?;
```

Bind the outcome, evidence, task ID, and previously read timestamp. Read the
record back and confirm the intended values; a statement returning no rows
does not prove an update occurred. Investigate stale state rather than retrying
without the guards.

## Resume and report

At the start of related work, read outstanding items and accepted requirements
and decisions relevant to that work. Do not assume database claims are current:
check source documents, implementation, repository changes, and cited evidence.
Project documents remain authoritative contracts; tracking is not a replacement.

This query lists candidate tasks with no unfinished prerequisite:

```sql
SELECT w.id, w.title, w.priority, w.acceptance
FROM work_items AS w
WHERE w.kind = 'task' AND w.status = 'open'
  AND NOT EXISTS (
      SELECT 1
      FROM work_links AS l
      JOIN work_items AS prerequisite ON prerequisite.id = l.target_id
      WHERE l.item_id = w.id AND l.relation = 'depends_on'
        AND prerequisite.status NOT IN ('done', 'verified', 'resolved', 'accepted')
  )
ORDER BY w.priority, w.created_at, w.id
LIMIT 25;
```

An accepted decision or requirement establishes direction; it does not prove
implementation. Link to a task or verified requirement when execution depends
on delivered behavior. Do not automatically treat cancelled or superseded
prerequisites as satisfied; reconcile those dependencies explicitly.

Before handing off, persist new work, blockers, decisions, and actual verification.
Summarize completed and remaining work with IDs and the next concrete action.
If SQLite MCP is unavailable, report that persistence is blocked; do not silently
substitute session-only storage or claim the tracking database was updated.
