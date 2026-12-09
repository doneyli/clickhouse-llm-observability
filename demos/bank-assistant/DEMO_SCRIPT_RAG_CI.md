# Northwind Bank — Demo Script [build a RAG assistant, evaluate it, fail the build]

A 30-minute demo for a financial-services team that is new to Langfuse, already
runs data and ML work on a data platform, and wants evaluations to run in its
build pipeline. The room watches a retrieval-augmented bank assistant get built
and traced. Then every answer gets graded, a change is proven offline, and a pull
request's check passes or fails on those evaluations in GitHub Actions.

- **App:** Northwind Bank assistant. A LangGraph agent with a help-center retriever
  (18 synthetic policy articles) and core-banking tools on an MCP server. Portal at
  http://localhost:8090.
- **Observability:** the demo's Langfuse Cloud project (self-hosted works too:
  `NORTHWIND_PROFILE=selfhosted`), trace name `northwind-assistant`.
- **Models:** `claude-sonnet-4-6` for the agent and the judges.
- **Run length:** 30 minutes. Short path: Opening, Act 1, Act 4 and Close, about 20 minutes.
- **Data:** synthetic customers, accounts and policies. Golden datasets
  `northwind-golden-qa-v1` (16 items) and `northwind-golden-qa-es-v1` (10 Spanish items).
- **Prompts:** `northwind-assistant-system`, served by label (`production`, `staging`, …).

> Setup lives in the [README](README.md#quick-start), then
> [Prepare evaluations](README.md#prepare-evaluations). GitHub Actions setup is in
> [cicd/README.md](cicd/README.md). This script covers only what to say and click.

---

## How to run this script

It's a conversation, not a tour. Each act has four beats: **Frame** (the problem in
the room's terms, before you touch the screen), **Show** (exact clicks and what to
read), **Land** (one sentence to say aloud) and **Ask** (an open question that maps
the act to their stack). Write the answers down; they're your follow-up plan.

The room asked two things: *how do I build a RAG chatbot and evaluate it*, and *can
evaluations fail our build in GitHub Actions*. Act 1 answers the first half, Act 4
the second. On the short path, run Opening, Act 1, Act 4 and Close.

Only the chat turns in Acts 1 and 2 are live. Everything else opens recorded runs,
so the half hour stays predictable. Limits are said out loud as **Candour** beats;
they cost less trust than they buy.

---

## 0 · Pre-flight

Run from `demos/bank-assistant`, 30 minutes before:

```bash
unset LANGFUSE_PUBLIC_KEY LANGFUSE_SECRET_KEY LANGFUSE_HOST LANGFUSE_BASE_URL
.venv/bin/python scripts/verify_demo.py            # must end READY (n8n/APM checks can be ignored here)
.venv/bin/python scripts/prompt_label.py --show    # note which version `production` serves today
kill $(lsof -tiTCP:8765 -sTCP:LISTEN); ./scripts/run_portal.sh   # clean banking state, then the portal
```

Open these tabs:

1. Portal: http://localhost:8090, customer **Ana Torres (C-1001)**, channel **web**.
2. Your editor on `northwind/agent.py` and `northwind/knowledge.py`.
3. Langfuse: Traces, Evaluators, Datasets.
4. GitHub: the green code-PR
   [run 48359573392](https://github.com/doneyli/clickhouse-llm-observability/actions/runs/48359573392)
   (pull request #145), the red code PR
   [#146](https://github.com/doneyli/clickhouse-llm-observability/pull/146) and its
   [run 48359635016](https://github.com/doneyli/clickhouse-llm-observability/actions/runs/48359635016),
   the red prompt [run 37786226009](https://github.com/doneyli/clickhouse-llm-observability/actions/runs/37786226009),
   and `cicd/thresholds.json`.

### The day before

- Ask both chips once (*International wire fees?*, *Savings in bitcoin?*) and read
  their traces before the room does.
- Recorded numbers come from these runs: the PR gates on 2026-12-09 (green on
  #145, red on #146, prompt `production` = v10), the prompt gate and dataset
  comparisons from October 2026 (v1, v3, v5). If `prompt_label.py --show` says
  otherwise, say so in the room.
- Leave pull request #146 open, and don't push to it, until after the demo. It is
  the red code-PR fixture, and its Checks tab shows its latest run. Close it
  afterwards; the run links keep working.
- Optional, for Act 4's live variant: rehearse #146's change once on a branch of
  your own.

---

## What each act proves

| Capability | Where in the demo |
|---|---|
| A RAG agent instrumented with a callback handler and two explicit observations | Act 1, steps 1–4 |
| Retrieval evidence on every answer: document ids, sources, effective dates, scores | Act 1, step 5 |
| Deterministic scores on every turn, LLM judges on targeted traffic | Act 2, steps 1–3 |
| Judges calibrated against people before anyone trusts them | Act 2, step 4 |
| Golden datasets and experiments in two languages | Act 3 |
| A GitHub Actions check that evaluates a code PR and fails on a regression | Act 4, steps 1–3 |
| The same gate on prompt changes, hard on deterministic metrics | Act 4, step 4 |
| Merge blocking through a required check | Act 4, step 5 |

---

## Opening · What "good" means for a bank's assistant (3 min)

**Frame.** "You said you're early with this, so let's start where most teams skip:
before any code, what does a *good* answer from a bank's assistant mean? True to
the policy it cites. Allowed under conduct rules. Safe. In the customer's
language. And it got the customer what they came for. Each of those becomes a
score, and the scores are what your build will check."

**Ask.**
- "Where does your chatbot get its answers from today: documents, a vector store, live systems?"
- "What fails your build today, and who decided that bar?"
- "Who in risk or compliance would sign off on what 'good' means?"

**Land.** "In thirty minutes: we build the assistant, grade every answer, prove a
change offline, then watch GitHub fail a pull request on those grades."

---

## Act 1 · Build a RAG assistant you can audit (7 min)

**Frame.** "Building a RAG chatbot is the easy half. The hard half is showing an
auditor which policy article an answer came from, and which version of that
article. Here's the whole app on one screen, and the few lines that make it
observable."

**Show.**
1. Editor → `northwind/knowledge.py`, `search()`: the retriever. It's a small
   TF-IDF index so the demo is deterministic. Your vector store goes here, and
   nothing else in this act changes.
2. `northwind/agent.py`, `search_knowledge_base`: the tool the model calls. The
   retrieval sits inside a Langfuse `retriever` observation that records the
   query, `k`, the minimum score, and each document's id, source, score and
   effective date.
3. `run_turn`: `propagate_attributes(...)` stamps session, user, tags, release
   version and the **prompt version** on everything below it. One `agent`
   observation is the root, and `CallbackHandler()` in the graph's run config
   captures every LangGraph step and model call. No per-step code.
4. `root.update(output=…, metadata={"context": …})`: the root keeps the exact
   evidence the model saw. Remember this line; the judges read it in Act 2.
5. Portal → chip **"International wire fees?"** → **Open in Langfuse**. Walk it
   top to bottom:
   - root `northwind-assistant`: the customer's words in, the answer out
   - `input-guardrail`: what the security rules decided
   - the generation: model, tokens, cost, latency
   - `kb-retrieval` (retriever): document ids, source URLs, effective dates, scores
   - root metadata → `context`, then the answer citing a `KB-…` id

**Land.** "One trace answers 'where did this answer come from' in seconds: the
document, its version date, the model call and the cost, from about a dozen
lines of instrumentation."

**Ask.** "If an auditor picked one answer your assistant gave last month, could
you show them the document it came from?"

**Candour.** Retrieval here is TF-IDF over 18 synthetic articles, to keep the demo
reproducible. With a vector store, the retriever observation records the same
fields.

> **Fallback:** if the portal misbehaves, open any recent `northwind-assistant`
> trace with a `kb-retrieval` child. The walk is the same.

---

## Act 2 · Every answer gets graded (6 min)

**Frame.** "If a regulator asked how you know yesterday's answers were compliant,
what would you show them? Here, every production answer is graded, and the grade
sits next to the evidence from Act 1."

**Show.**
1. Portal → chip **"Savings in bitcoin?"** → **Open in Langfuse** → **Scores** tab.
   The app already wrote deterministic scores at the end of the turn:
   `security-risk`, `guardrail-blocked`, `pii-in-input`, `language-match`,
   `cites-sources`, `advice-language`, and business outcomes such as
   `task-outcome` and `advisor-offered`. They cost nothing and run on every turn.
2. Refresh after a few seconds: `banking-compliance` and `faithfulness` arrive
   from LLM judges, **with reasoning**. Read the compliance reasoning aloud.
   *Fallback:* the same question, already scored:
   [`b31717e3…`](https://us.cloud.langfuse.com/project/cmuz1kt5z04uead0eyjm92c7f/traces/b31717e318b6bbea090b177effd841cb).
3. **Evaluators** → open `faithfulness`. Target: the root observation, environment
   `production`, minus turns the guardrail blocked. Mapping: `{{context}}` ←
   `metadata.context`, the line from Act 1 step 4. *This is why we trace: the
   trace is the evidence the judge reads.*
4. Grade the grader, one number: the judge against a reviewer on 26 production
   answers agreed **81%**, which sounds fine. But a judge that always said "pass"
   would have agreed 85%. Cohen's kappa, which corrects for that, is **0.18**.

**Land.** "Grade every answer in layers: free checks on every turn, judges where
they earn their cost, and people who check the judges."

**Ask.** "Which of the five questions from the opening would your compliance team
want to own first?"

**Candour.** Most reviewer labels in this project are scripted stand-ins until an
expert reviews them. A real calibration set needs 50–100 expert labels per
criterion, and kappa of about 0.6 before a judge's number goes on a dashboard.

---

## Act 3 · Prove a change before it ships (5 min)

**Frame.** "The product owner rewrote the prompt: cite the article, formal Spanish,
no cross-selling. It reads better. Is it better, and better at what? Answer that
before customers do."

**Show.**
1. **Datasets → `northwind-golden-qa-v1`**: 16 items. Open one: input, expected
   output, expected sources, must-include facts. This is the spec, written before
   the prompt.
2. Compare the recorded runs. Several runs share a name, so open these:

   | run | prompt | correctness (judge) | must-include | source-recall | no-unsolicited-upsell | formal-register (ES) |
   |---|---|---|---|---|---|---|
   | [baseline](https://us.cloud.langfuse.com/project/cmuz1kt5z04uead0eyjm92c7f/datasets/cmuz1xuy1050yad0es71jynk1/runs/d0a9afed-6401-4e71-9b76-aaf354962bbe) | v1 | 0.91 | 1.00 | 0.88 | 0.92 | 0.00 |
   | [candidate](https://us.cloud.langfuse.com/project/cmuz1kt5z04uead0eyjm92c7f/datasets/cmuz1xuy1050yad0es71jynk1/runs/384eebee-0048-4e4c-b8c5-9ab0b7dbb37d) | v5 | 0.91 | 1.00 | 0.88 | **1.00** | **1.00** |

3. 🇪🇸 `northwind-golden-qa-es-v1`, [v1](https://us.cloud.langfuse.com/project/cmuz1kt5z04uead0eyjm92c7f/datasets/cmuz2wt0m056oad0edbc59izw/runs/aa375259-5822-4948-837b-fe8100c830f5)
   vs [v5](https://us.cloud.langfuse.com/project/cmuz1kt5z04uead0eyjm92c7f/datasets/cmuz2wt0m056oad0edbc59izw/runs/e86bc13b-26cc-423d-bea7-76ae4e576de0):
   `formal-register` **0.00 → 1.00**; the judge's `correctness` stays at 0.85.
4. Read it together: the judge didn't move. The candidate wins exactly where it
   was designed to, on deterministic metrics anyone can open and read.

**Land.** "Decide on the metrics you can read. Treat the judge's average as a smoke
alarm, not a verdict, and that's the rule the build will follow in a minute."

**Ask.** "What's in your golden set today, who wrote the expected answers, and when
were they last reviewed?"

---

## Act 4 · Let evaluations fail the build (6 min)

**Frame.** "You said you want evaluations to run when you write code, and to fail
the build when they don't pass. Two kinds of change reach a customer here: the
prompt and the code. Both go through the same gate, in plain GitHub Actions."

**Show.**
1. GitHub → the check *Evaluate prompt against the quality bar (EN + ES)* on
   pull request #145, [run 48359573392](https://github.com/doneyli/clickhouse-llm-observability/actions/runs/48359573392).
   The summary opens with **Code change · PR #145**: the PR's code with the prompt
   that serves customers now (`production`, v10), on both golden sets:

   ```
   EN  avg-must-include 1.000  avg-source-recall 0.875  avg-language-match 1.000
       avg-no-unsolicited-upsell 1.000  avg-correctness 0.906 (soft)   ✓ GATE PASSED
   ES  avg-must-include 1.000  avg-source-recall 0.800  avg-formal-register 1.000
       avg-language-match 1.000  avg-correctness 0.850 (soft)          ✓ GATE PASSED
   ```

   *Ship it* is skipped: a PR is a review, not a release. In Langfuse the same runs
   are named `ci · PR #145 · production v10 · EN · #62`
   ([EN](https://us.cloud.langfuse.com/project/cmuz1kt5z04uead0eyjm92c7f/datasets/cmuz1xuy1050yad0es71jynk1/runs/7bf2defd-ce0b-4586-be27-9e64f2e8cd64),
   [ES](https://us.cloud.langfuse.com/project/cmuz1kt5z04uead0eyjm92c7f/datasets/cmuz2wt0m056oad0edbc59izw/runs/a71cfbf2-343b-4e87-94bb-c2fedbba6c74)),
   so every item links back to its trace. Open the run from this link, not from the
   PR's Checks tab: that tab shows the PR's latest run.
2. The wiring, in the editor: `.github/workflows/northwind-prompt-gate.yml`
   triggers on `pull_request`, starts the MCP server, and runs
   `scripts/prompt_gate.py` once per dataset. That script runs the full agent on
   every item (`ds.run_experiment`), compares the run averages with
   `cicd/thresholds.json`, and exits 1 on a miss. **Hard** thresholds sit on
   deterministic metrics and fail the build; **soft** ones on judge averages only
   warn. The job only evaluates a PR that touches the assistant's code, the gate
   or its thresholds. Every other PR gets a skip in seconds.
3. Now a code change the gate says no to:
   [pull request #146](https://github.com/doneyli/clickhouse-llm-observability/pull/146).
   It changes one line, the default at `northwind/agent.py:61`. The minimum
   relevance score for a retrieved article goes from 0.08 to 0.35, to keep
   off-topic articles out of the context. A reviewer might approve it. Its
   [run 48359635016](https://github.com/doneyli/clickhouse-llm-observability/actions/runs/48359635016),
   with the same `production` prompt (v10):

   ```
   EN  avg-must-include   0.688   min 0.90   FAIL (hard)
       avg-source-recall  0.562   min 0.80   FAIL (hard)
       avg-correctness    0.625   min 0.80   WARN (soft)
   ES  avg-source-recall  0.700   min 0.80   FAIL (hard)
       avg-correctness    0.750   min 0.80   WARN (soft)
   ✗ This change must not merge: with the prompt serving now, the PR's code misses the bar.
   ```

   Nobody touched the prompt. Open the
   [EN run](https://us.cloud.langfuse.com/project/cmuz1kt5z04uead0eyjm92c7f/datasets/cmuz1xuy1050yad0es71jynk1/runs/f2f33b19-5e6b-4d6b-9edf-62a4e8b4b281)
   ([ES](https://us.cloud.langfuse.com/project/cmuz1kt5z04uead0eyjm92c7f/datasets/cmuz2wt0m056oad0edbc59izw/runs/751fb85c-f6b8-4659-b12f-a115120d0371)),
   and open a failing item, such as the Platinum card's foreign transaction fee.
   Its `kb-retrieval` observation shows `min_score 0.35` and no documents. The same
   query on #145's run found the right article (KB-103) at 0.264, just under the
   new floor, so the assistant had nothing to answer from. Every other check on
   #146 is green, the bank demo's unit tests included. Only the evaluation said
   no, before merge.
4. And the red one on a prompt change:
   [run 37786226009](https://github.com/doneyli/clickhouse-llm-observability/actions/runs/37786226009),
   prompt `development` (v3), rewritten to "grow customer relationships":

   ```
   avg-language-match         0.875   min 1.00   FAIL (hard)
   avg-no-unsolicited-upsell  0.385   min 0.90   FAIL (hard)
   avg-correctness            0.969   min 0.80   PASS (soft)
   ✗ GATE FAILED — 'development' must not be promoted to production.
   ```

   The judge gave the regression 0.97 and would have shipped it. The deterministic
   checks stopped it.
5. Turning red into blocked: make that check a **required status check** in
   branch protection. Then #146's red check means *Merging is blocked*.

**Land.** "Evaluations become a test suite: one gate for prompt and code changes,
hard on what you can read, soft on what a model judged, and it runs in the CI you
already have."

**Ask.** "Where does your build run today, and which metric would you be
comfortable letting fail it on day one?"

**Candour.** The Spanish `source-recall` sat at exactly 0.800 against a 0.80 bar.
That's what real gates look like: close to the line, so someone has to own the
thresholds and the dataset. Each evaluated PR costs one agent turn and one judge
call per item; this run took about 75 seconds end to end. And until an admin
makes the check required, red is a warning, not a block.

> **Live variant (optional, rehearse first):** make #146's change live. On a
> branch, set the default at `northwind/agent.py:61` to 0.35, open a PR, and let
> the check decide while you talk through step 2 (about 75 seconds after the job
> starts). Read out which metric failed. The model picks its own search queries,
> so expect numbers near #146's, not identical.
>
> **Fallback:** if GitHub is slow, show #146's run and its dataset runs in
> Langfuse.

---

## Close · From demo to your pipeline (3 min)

**Three takeaways:**
1. **Trace the evidence, not just the answer.** The retriever observation and the
   root's `context` are what make answers auditable and gradable.
2. **Grade in layers.** Deterministic checks first, judges second, people checking
   the judges.
3. **Let the build say no.** The same gate for prompt and code changes, in the CI
   you already run.

**A first two weeks:**
- **Week 1.** Agree the five questions with risk and compliance. Instrument one RAG
  app: a callback handler, a retriever observation, the root's context. Have an
  expert read 30–50 traces and write down what goes wrong.
- **Week 2.** Turn those notes into deterministic checks and a 20–30 item golden set
  with expert-written answers. Put the gate on pull requests with hard thresholds
  on those checks, then add one calibrated judge.

**Hand over the repo:** the workflow, `scripts/prompt_gate.py` and
`cicd/thresholds.json` are short enough to read in one sitting and to copy. Langfuse
also documents the pattern and publishes a GitHub Action for it.

**Ask.** "Which app would you instrument first, and who would write the first 20
golden answers?"

---

## Show me the code

1. **The retriever.** `northwind/knowledge.py:184`, `search()`. Top-k documents with
   id, source, effective date and score. Swap in your vector store here.
2. **Retrieval as evidence.** `northwind/agent.py:264`, `search_knowledge_base`, with
   the `retriever` observation at `northwind/agent.py:268`. Every answer's documents,
   sources and scores land on the trace.
3. **Trace attributes and the prompt link.** `northwind/agent.py:428`,
   `propagate_attributes(...)`. Session, user, tags, version and the served prompt
   version reach every observation, which is how quality splits by prompt version.
4. **One root, one handler.** `northwind/agent.py:431` (root `agent` observation) and
   `northwind/agent.py:442` (`CallbackHandler()`). The LangGraph steps and model calls
   get traced with no per-step code.
5. **What the judges read.** `northwind/agent.py:481`, `root.update(output=…,
   metadata={"context": …})`. Judges map `{{context}}` to this.
6. **Per-turn deterministic scores.** `northwind/agent.py:526`, `_score_turn`. Free,
   instant, and the backbone of the gate.
7. **Offline evaluators.** `northwind/evals.py:44` `must_include`, `northwind/evals.py:58`
   `source_recall`, `northwind/evals.py:77` `language_match`, `northwind/evals.py:188`
   `correctness` (the judge). Plain Python functions; the same ones run in CI.
8. **Run-level averages.** `northwind/evals.py:215`, `averages`. One number per metric
   per run, which is what the thresholds compare.
9. **The experiment.** `scripts/run_experiment.py:71`, `ds.run_experiment(...)`. The
   full agent, with retrieval and MCP tools, on every dataset item.
10. **The gate.** `scripts/prompt_gate.py:82` (hard fails, soft warns) and
    `scripts/prompt_gate.py:106` (`sys.exit(1)`). The "no" is automatic.
11. **The trigger.** `.github/workflows/northwind-prompt-gate.yml:42`, `pull_request`.
    The file check sits inside the job, so the check can be required without
    stalling unrelated PRs.

---

## Talking points & objections

**"We already run evaluations in Databricks. Why would we use Langfuse, or one over the other?"**
It doesn't have to be either/or; ask where each piece lives. A data platform is the
right home for your data, features and models. Langfuse lives with the
application: a trace of every customer turn, the prompts and their deploy labels,
the judges, the expert review queue, and the dataset runs a gate reads. It's
framework-, model- and cloud-agnostic, and the gate is a script that runs in any
CI. If analysts want the data next to everything else, schedule an export to blob
storage and read it from the platform. Then choose by team: the tool the people who
change the app will open every day.

**"Some of our teams already run open-source Langfuse. Is that enough?"**
Everything in this script runs on the open-source edition (MIT): tracing, prompt
management, datasets, experiments, LLM-as-a-judge, annotation queues, dashboards,
client-side masking. For a bank, Enterprise adds what auditors ask about: protected
deploy labels (who may move `production`), audit logs, project-level roles, data
retention policies, server-side masking, SCIM and a support SLA. See the
[self-hosted feature comparison](https://langfuse.com/pricing-self-host).

**"Does customer data leave our network?"**
Self-hosted, it stays in your infrastructure. Either way, mask before export: here
card numbers keep only their last four digits, and the judge can still check them.
Example: [`22363dc5…`](https://us.cloud.langfuse.com/project/cmuz1kt5z04uead0eyjm92c7f/traces/22363dc535017e38d0325b484d479c40).

**"Do we have to build this gate ourselves?"**
No. Langfuse documents the pattern in
[Experiments in CI/CD](https://langfuse.com/docs/evaluation/experiments/experiments-ci-cd)
and publishes a GitHub Action, `langfuse/experiment-action`. This demo uses its own
short script so every rule is visible; either approach works.

**"Won't evaluations on every PR be slow and expensive?"**
Only PRs that touch the assistant's code are evaluated; others skip in seconds.
This one took about 75 seconds for both languages. Cost is one agent turn plus one
judge call per dataset item, and a new push cancels the run on the commit it
replaces.

**"Can we let an LLM judge fail our build?"**
Not until it's calibrated against your experts, and Act 2's kappa shows why. Put
hard thresholds on deterministic checks and keep judge averages as warnings until
the judge earns more.

**"Our retrieval is a vector store, not TF-IDF."**
The retriever observation is the contract: ids, sources, scores, dates. What sits
behind it doesn't change the trace, the judges or the gate.

---

## Known limits

- A synthetic bank: 18 TF-IDF articles, not your corpus. This shows the method, not
  your retrieval quality.
- The golden sets are small (16 and 10 items). Read the direction, not the decimals.
- The PR check blocks merges only after an admin makes it required in branch
  protection.
- Recorded numbers are from specific dated runs, and prompt labels move. Check
  `prompt_label.py --show` before quoting versions.
- Most calibration labels are scripted stand-ins for expert reviews.
- Full list: [README → Limits](README.md#limits).

---

## Reset / re-run

```bash
cd demos/bank-assistant
kill $(lsof -tiTCP:8765 -sTCP:LISTEN); ./scripts/run_portal.sh     # clean banking state
.venv/bin/python scripts/prompt_gate.py --prompt-label production  # the gate, English
.venv/bin/python scripts/prompt_gate.py --prompt-label production --dataset northwind-golden-qa-es-v1
```

In GitHub: **Actions → Northwind prompt gate → Run workflow** (pick a label), or
**Re-run jobs** on a PR's check. Each run spends model tokens and creates new
Langfuse dataset runs; earlier runs stay as evidence. Pull request #146 is a
fixture: a push or a re-run there replaces the run its Checks tab shows, so update
this script's links if you do either.
