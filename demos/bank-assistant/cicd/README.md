# Prompt Quality Gate

The gate evaluates a labelled `northwind-assistant-system` prompt against
the English and Spanish golden datasets. It compares run averages with
[thresholds.json](thresholds.json):

- **Hard thresholds:** deterministic checks; a failed or missing metric exits 1.
- **Soft thresholds:** LLM-judge averages; a failed or missing metric warns.
- **Unresolved label:** aborts rather than evaluating the fallback prompt.
- **Report-only mode:** `--warn-only` returns 0 even when hard checks fail.

Dataset-specific thresholds extend the defaults; the Spanish set adds formal
register and requires perfect language matching.

## Run Locally

Complete the [quick start](../README.md#quick-start) and
[evaluation setup](../README.md#prepare-evaluations). MCP must be running.
Run commands from `demos/bank-assistant`, not `cicd/`.

```bash
.venv/bin/python scripts/prompt_gate.py --prompt-label staging
.venv/bin/python scripts/prompt_gate.py --prompt-label staging \
  --dataset northwind-golden-qa-es-v1
```

Both gates must exit 0 before promoting the candidate. To demonstrate a
regression, substitute `development`; the seeded growth prompt is intended
to fail. Each run consumes model tokens and prints a Langfuse evidence link.

## Set Up GitHub Actions

Use [northwind-prompt-gate.yml](../../../.github/workflows/northwind-prompt-gate.yml)
in your repository.

1. Add repository secrets: `NORTHWIND_LANGFUSE_BASE_URL`,
   `NORTHWIND_LANGFUSE_PUBLIC_KEY`, `NORTHWIND_LANGFUSE_SECRET_KEY`,
   and `ANTHROPIC_API_KEY`. They must point to the same project you seeded.
2. In Langfuse, open **Prompts > Automations > Create Automation**.
3. Select prompt **Created** and **Updated** events. Filter to
   `northwind-assistant-system`.
4. Choose **GitHub Repository Dispatch**. Set the URL to
   `https://api.github.com/repos/<owner>/<repo>/dispatches` and event type
   `northwind-prompt-update`. A fine-grained GitHub token needs repository
   **Contents: write** permission for this endpoint
   ([GitHub requirements](https://docs.github.com/en/rest/repos/repos#create-a-repository-dispatch-event)).
5. In GitHub, open **Actions > Northwind prompt gate > Run workflow**.
   Run `development`, then `staging`. Check the verdict, metric table,
   and Langfuse link in each job summary.

Automation setup is a Langfuse UI step. The workflow also supports manual runs.

## Workflow Behavior

```text
Prompt change -> Repository dispatch -> Select label
  -> English gate -> Spanish gate -> "Ship it" summary (production only)
```

The workflow skips other prompts, unlabelled versions, and unsupported labels.
A skipped run makes no quality claim. A failed gate prevents the dependent
**Ship it** job; that job only writes a summary and does not move prompt labels.

The assistant reads the `production` label at runtime with a 10-second cache.
Moving that label changes the served prompt before a dispatched CI run finishes.
For a release check, evaluate `staging` first, then promote it after both gates
pass. Enforcing this sequence requires label protection and a controlled
promotion process; the demonstration workflow alone does not prevent a direct
`production` label change.

## Code Changes

A prompt is not the only thing that can make answers worse. A pull request
that changes the assistant's code runs the same gate: the PR's code, with the
prompt that serves customers now (`production`), on both golden datasets.

```text
Pull request -> English gate -> Spanish gate -> PR check (red or green)
```

- **What it evaluates:** a PR that changes anything under `northwind/` (agent,
  retrieval, tools, evaluators), `scripts/prompt_gate.py`,
  `scripts/run_experiment.py`, `cicd/thresholds.json`, `requirements.txt` or
  the workflow itself. Each of those runs costs model tokens. Every other PR
  gets a skip in a few seconds and spends none.
- **What it reports:** the job summary names the PR and commit, and the
  Langfuse dataset runs are named `ci · PR #<n> · production v<version> · …`.
  The verdict is about the code (`prompt_gate.py --change code`): a red run says
  the change must not merge. The Spanish set runs even when English failed, so a
  red run reports both. A new push cancels the run on the commit it replaces.
  Recorded examples: green on #145
  ([run 48359573392](https://github.com/doneyli/clickhouse-llm-observability/actions/runs/48359573392)),
  red on the fixture #146, a retrieval threshold change
  ([run 48359635016](https://github.com/doneyli/clickhouse-llm-observability/actions/runs/48359635016)).
- **What it never does:** announce a deploy. **Ship it** runs only for prompt
  changes.
- **Blocking the merge:** a red check fails the PR. To block the merge, make
  *Evaluate prompt against the quality bar (EN + ES)* a required status check in
  branch protection. That is a repository setting; the workflow cannot set it.
  The workflow has no `paths:` filter on purpose: GitHub leaves a path-filtered
  required check pending on the PRs it skips, which would block every unrelated
  PR. The file check happens inside the job instead.
- **Forks and Dependabot:** those pull requests get no repository secrets. The
  gate fails and says so rather than passing a change it did not evaluate.
