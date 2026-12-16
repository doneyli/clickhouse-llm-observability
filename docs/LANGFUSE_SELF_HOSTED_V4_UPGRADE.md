# Self-hosted Langfuse v4 upgrade

## Latest minor upgrade: 2026-12-15

Upgraded the instance at <http://localhost:3001> from **4.95.0** to **4.99.0**,
the latest stable [official release](https://github.com/langfuse/langfuse/releases/tag/v4.99.0)
on this date. Both web and worker images are pinned to `4.99.0` in
`docker-compose.yaml`. ClickHouse, the other storage services, and the v4
dual-write and historical-backfill settings are unchanged. The instance had moved
from 4.79.0 to 4.95.0 on 2026-12-08 by the same procedure (private checkpoint
`backups/langfuse-4.95.0-pre-20261208/`).

This was a lighter checkpoint than the 2026-11-13 one: a PostgreSQL custom-format
dump and a copy of the Compose file, taken with the stack running, in the private,
Git-ignored `backups/langfuse-4.99.0-pre-20261215/`. No volume archives or record
inventories were taken.

Recreated only web and worker. Verified:

- Web health reports version `4.99.0`. Both containers report healthy, and the
  web log ends with "All migrations have been successfully applied."
- The demo user signs in and the UI displays v4.99.0.
- In the dashboard widget editor, a two-query widget with an `A / B` formula
  renders as a line chart, and the Add widget dialog offers the Markdown tile.

Not re-verified in this upgrade: record counts, ClickHouse row counts, and the
API smoke trace from the 2026-11-13 run.

## Minor upgrade: 2026-11-13

Upgraded the instance at <http://localhost:3001> from **4.76.0** to
**4.79.0**, the latest stable [official release](https://github.com/langfuse/langfuse/releases/tag/v4.79.0)
verified on this date. Both web and worker images are pinned to `4.79.0` in
`docker-compose.yaml`. ClickHouse and the other storage services retain their
existing versions. The v4 dual-write and historical-backfill settings remain
unchanged, including the pending cleanup gate described below.

Before startup migrations, captured a consistent local backup with application
writers stopped: PostgreSQL dump and globals, cold archives of all four storage
volumes, deployment configuration, private environment, container metadata, and
record inventories. Checksums are recorded, and the PostgreSQL dump is readable
by `pg_restore`. The private, Git-ignored checkpoint is
`backups/langfuse-4.79.0-20261113-001115/`.

Recreated only web and worker, retaining the existing admin portal Compose
override and its private `ADMIN_API_KEY`. Verified:

- Web health reports version `4.79.0`; worker health reports HTTP 200 with event
  propagation not stuck. Both containers are healthy, with no unfinished Prisma
  migrations or failed background migrations.
- Record counts and sorted identity hashes match for all inventoried control
  tables: 2 organizations, 6 users, 12 projects, 18 API keys, 53 prompt versions,
  24 datasets, 609 dataset items, 28 evaluator configurations, 31 evaluator
  templates, 5 LLM connections, and 17 score configurations.
- Existing ClickHouse tracing-table row counts match the checkpoint: 62,941
  traces, 383,073 observations, and 21,689 scores, before the new smoke trace.
- A synthetic root span and child generation are readable through Observations
  API v2 with populated input/output, correct parentage, session/user/tags,
  15 assigned tokens, and $0.00003 assigned cost. No model API call was made.
- Scores API v3 returns the submitted boolean score plus automatic
  `credential-leak` and `leak-type` code-evaluator scores.
- A historical pre-upgrade root/child trace remains readable with input/output.

Smoke trace: [server-upgrade-4.79.0-smoke](http://localhost:3001/project/demo-project/traces/6612d09f976f3a598038fa57682ca034).
Verification artifacts are stored with the private checkpoint. The original
v3-to-v4 upgrade and cutover constraints follow.

## Initial v4 migration: 2026-11-08

Date: 2026-11-08 (America/Toronto). Target: <http://localhost:3001>.

The initial migration upgraded web and worker to **4.76.0**, the latest stable release at the time, verified
against the [official release](https://github.com/langfuse/langfuse/releases/tag/v4.76.0).
ClickHouse runs **26.3.62.3**, matching that release's
[upstream Compose configuration](https://github.com/langfuse/langfuse/blob/v4.76.0/docker-compose.yml).
PostgreSQL 16 and Redis 7.4.7 already satisfied the infrastructure requirements.

The server upgrade is separate from the eventual `events_only` cutover. This
instance uses `dual` writes and native OTel `dual_write` so existing dashboard
queries and legacy evaluators continue to work. The demo user has switched to
the latest UI. Historical backfill is complete and verified.

## Execution

Followed the [official v3-to-v4 guide](https://langfuse.com/self-hosting/upgrade/upgrade-guides/upgrade-v3-to-v4):

1. Captured consistent backups of PostgreSQL, ClickHouse, MinIO, Redis, environment,
   container metadata, and Compose configuration with all application writers stopped.
2. Upgraded ClickHouse from 25.8.16.34 to 26.3.62.3. Verified UTC and unchanged
   tracing-table row inventories. Existing ClickHouse grants covered v4's requirements.
3. Upgraded both server images from 3.221.1 to the latest v3 checkpoint, **3.227.0**.
   Its additional webhook-header migration completed, and required v3 migrations
   had no unfinished or failed rows.
4. Captured another consistent backup immediately before the v4 schema migration.
5. Upgraded web and worker together to 4.76.0, initially keeping historic backfill
   disabled. Verified fresh observations, scoring, legacy reads, and worker health.
6. Enabled historic backfill. Retained old tables and the optional intermediate
   scratch table for inspection and rollback.

For this small local dataset, set the supported backfill argument
`pollIntervalMs=1000` on steps 1–4 and `concurrency=2` on steps 1–3, preserving
their gates and saved state. Step 4 processes serial batches of 200 dataset-run
items. Gracefully restarted the worker and verified it resumed completed chunks.
The partition/part migration arguments are implemented by the
[upstream backfill utility](https://github.com/langfuse/langfuse/blob/v4.76.0/worker/src/backgroundMigrations/utils/backfillBase.ts).

The five pre-registered `20260701_v4_step_*` migrations were intentionally dormant
on v3: their `args.envGate` entries referenced disabled environment gates.
They were not failed v3 migrations and
were never marked finished manually. The
[v3 migration manager](https://github.com/langfuse/langfuse/blob/v3.227.0/worker/src/backgroundMigrations/backgroundMigrationManager.ts)
selects only migrations whose gates are enabled.

## Verification

- Web `/api/public/health`: HTTP 200, version 4.76.0.
- Worker `/api/health?failIfEventPropagationStuck=true`: HTTP 200; propagation not stuck.
  Its healthcheck uses `langfuse-worker:3030`, matching the address the worker binds.
- Existing demo credentials still sign in; the UI displays v4.76.0.
- Observations API v2 returned a new root span and child generation with matching
  session/user/tags, root input/output, and the correct parent relationship.
- Scores API v3 returned the submitted boolean score and two automatically generated
  code-evaluator scores (`credential-leak` and `leak-type`).
- Metrics API v2 returned the synthetic session's 15 tokens and $0.00003 assigned cost.
  The smoke check made no model API call.
- Observations API v2 also returned a representative pre-November trace with child
  observations and populated root input/output after backfill.
- All projects and evaluator identities/statuses/targets matched the pre-upgrade inventory.
- Restored the pre-v4 PostgreSQL dump into an isolated temporary container, compared
  record counts with the upgraded database, and removed the temporary container.

Preserved record counts:

| Records | Count |
|---|---:|
| Organizations / users | 1 / 2 |
| Projects / API keys | 9 / 14 |
| Prompt versions | 50 |
| Datasets / dataset items | 23 / 608 |
| Evaluator configurations / templates | 28 / 31 |
| LLM connections | 5 |

Six demo code-evaluator jobs and four `obs-eval*` judge jobs remain active. Blob
storage, PostHog, and Mixpanel integration tables each had zero configured exports.

Smoke trace: [server-v4-upgrade-smoke](http://localhost:3001/project/demo-project/traces/6747d03ca063342490b0b0d5423d6b15).
The broader `./setup.sh --status` check passed its Langfuse checks. LibreChat was
already stopped before this upgrade and remains stopped; this was a Langfuse-only
upgrade, not deployment of the other demo services.

### Historical backfill

All four required backfill steps finished successfully on 2026-11-08, at
23:07:11 America/Toronto (2026-11-09 04:07:11 UTC). A comparison across all projects
found **zero missing legacy trace keys and zero missing observation keys**:

- 62,327 distinct `(project_id, trace_id)` pairs are present in both models.
- All 379,205 legacy observation records have matching v4 keys.
- The new model contains 441,532 distinct observation keys, including virtual roots.

The legacy traces table has 62,328 rows under `FINAL` but 62,327 distinct project/trace
pairs; the coverage comparison uses keys rather than assuming those row counts match.
The complete SQL results are saved at
`backups/langfuse-v4-20261108/historical-coverage.tsv`.

Inspect migration state with:

```bash
docker exec langfuse-postgres psql -U langfuse -d langfuse -c \
  "SELECT name, finished_at, failed_at, failed_reason FROM background_migrations WHERE name LIKE '20260701%' ORDER BY name"
```

Steps 1–4 are finished. Step 5 intentionally stays pending because
`LANGFUSE_BACKGROUND_MIGRATION_V4_DROP_PID_TID_SORTING_TABLES=false` preserves
the intermediate table. Legacy tracing tables remain intact.

## Remaining cutover work

Readiness below distinguishes the running dual-mode server from the additional
work needed before an `events_only` cutover.

| Area | Status | Evidence / next action |
|---|---|---|
| Project access | ready | Nine projects preserved; demo sign-in verified. |
| SDK/instrumentation | ready | Existing SDK 4.14.4 smoke passed, including hierarchy, shared attributes, usage, and scores; dual mode retains compatibility for other producers. Re-audit every producer before `events_only`. |
| Trace evaluators | manual action | Three active legacy trace rules: two in real-estate and one in Finance Evals. Preserve them until observation-level successors are validated. Review [migration status](http://localhost:3001/v4-migration). |
| Dataset evaluators | manual action | One active legacy dataset rule in Finance Evals. Validate an experiment-level successor before cutover. Review [Finance Evals](http://localhost:3001/project/cmnxiq6uf000wth07hugyc34y/evals). |
| Direct APIs | manual action | `dashboard/clickhouse_client.py` reads legacy ClickHouse tables; `dashboard/langfuse_client.py` uses legacy REST endpoints. Migrate these consumers before stopping dual writes. |
| Exports | ready | No configured blob-storage, PostHog, or Mixpanel exports to migrate. |
| Verification/rollback | ready | Live v4 checks, full historic key coverage, backup checksums, and isolated PostgreSQL restore passed. Retain both backup checkpoints; remaining consumer/evaluator work above still blocks `events_only`. |

Do not change to `events_only` while the above consumers and legacy evaluator
contracts remain. The server's [migration status page](http://localhost:3001/v4-migration)
identifies real-estate and Finance Evals as the two projects with legacy evaluators.
No evaluators were disabled, replaced, or deleted during the server upgrade.

## Backups and rollback

Local, Git-ignored backup root: `backups/langfuse-v4-20261108/` (private directory).
It contains `before-infrastructure/` and `before-v4/`, each with cold volume tar
archives, a custom PostgreSQL dump, globals, configuration, inventories, and
`SHA256SUMS`. These files include credentials and stay local. The v3 checkpoint
override is saved at `backups/langfuse-v4-20261108/v3-checkpoint.yaml`.

An image-only downgrade cannot undo v4's schema changes. To roll back, stop
application writers and data services, restore the matching four volume archives
into separate recovery volumes, restore the matching private environment and
Compose configuration, and use the matching image versions. The immediate
pre-v4 checkpoint runs 3.227.0 with ClickHouse 26.3.62.3 via the saved override;
the original checkpoint runs 3.221.1 with ClickHouse 25.8. Validate recovery before
repointing the instance. A restore discards writes made after that checkpoint.

Do not truncate the old tables, drop scratch tables, or run the destructive reset
script as part of this upgrade.
