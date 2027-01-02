# lex-eval

## Scoped local project review

An authorized build operation can review a complete first-party project before
publishing candidate files. The caller retains operation-specific authorization,
current approval and workload checks; source pins do not grant permission:

```ruby
client = Legion::Extensions::Eval::Client.new(
  project_roots: [approved_project_path]
)
result = client.review_project(
  path: approved_project_path,
  sources: { 'lib/example/runner.rb' => candidate_bytes },
  context: { source: :approved_build }
)
```

Every supplied change receives syntax and security checks before execution.
Eval stages one complete candidate overlay in a private copy, preserving
the project's spec helpers, relative paths, configuration, Gemfile and lockfile.
Existing local-only Exec `verify_project` runs its full RSpec and RuboCop checks.
Each file then receives the ordinary configured independent review and quality
gates using that same verified snapshot. Nothing is written to the input project
or loaded into the controller. A failed test or rejected review cannot approve.

The result includes `success`, `verdict`, per-target absolute `files_sha256`,
candidate `project_sha256`, `spec_sha256`, and complete original relative
`input_pins`, plus sanitized `reviews` and the actual Exec `verification` result.
The publisher must recheck these pins before writing the complete approved batch.
Review results omit full code/spec bodies. Missing capabilities, bundle lock,
specs, local Exec, required test policy, stale files, links or private environment
files fail closed. `review.project_file_limit` and `review.project_input_bytes`
bound the snapshot.

The approved root must match an explicit `project_roots` entry. Exec must be
installed and enabled with the local verification operation available. Extension-wide
MCP/remote availability does not grant or deny this operation. Specs and configuration
must be approved for the operation;
temporary files and a private HOME are not an OS sandbox for arbitrary code.
This API does not change `review_generated`, create owner approval, publish a
product, or establish the separate authenticated blind-comparison contract.

A logical `review_models` pin contains `provider`, `instance` and `model`.
Legacy `max_tokens` route data remains accepted for compatibility, but Eval does
not pass it to the model or claim an output cap from it. A requested
`maximum_attempts` remains unsupported: public chat does not establish a physical
attempt bound, so Eval refuses that guarantee rather than inventing one.

Logical review uses public `Legion::LLM.chat` from released legion-llm 0.16.41 or
later. It sends one canonical user entry through `messages:`, keeps normal eligible
tools, asks for JSON in the review prompt, and strictly parses and validates that
returned content locally.
Eval does not add a JSON-schema requirement, helper wrapper, tool suppression,
output cap or internal caller identity. One logical Router attempt still does not
prove one physical provider submission.

For a controlled route, Eval accepts only actual terminal facts from the typed
response: a non-empty request ID, exact selected provider/instance/model routing,
a terminal stop, and positive output-token usage. It never derives an
`output_limit`, model revision or other receipt field. Missing or mismatched facts
remain unassessed with no fallback or reroll; requested pins are not evidence.
Existing immutable records keep their original identities and outcomes.

`include_metadata: true` remains an ordinary optional response option through
review, escalation and experiment calls. CodeReview requests native receipts;
only metadata actually returned by the producer is preserved. Older producers
can omit it while returning an ordinary grade. Controlled requests cannot obtain
a passing result by disabling the LLM stage. Direct CodeReview control aliases
remain unsupported; use its existing `review_models` interface.

The released-core suite uses core 0.16.41. A separate native CI companion pins
the genuine #238 implementation and substitutes only the final provider HTTP
adapter: Request, Router, Selection, provider translation and terminal metadata
remain native. Runtime installation adds no mandatory LLM or provider dependency.



## Native blind check comparisons

A local client with an explicit evidence-enabled `SpecRunner`, private
`comparison_root`, and an authenticated native `execution_reader` service exposes:

- `freeze_check_comparison(plan:)`
- `evaluate_check_vector(plan_id:, arm_id:, case_id:, source:, execution_binding:)`
- `score_check_comparison(plan_id:)`
- `decide_check_comparison(plan_id:, reveal:)`

The version-1 plan pins opaque arms, cases, a complete matched execution order,
common settings/control identities and a salted origin commitment. Each case pins
spec, prelude, check mapping and control files by absolute path and SHA256, plus
original raw source, one shared authenticated baseline and reset identity. Mapping
rows bind `check_id`, `native_rspec_id`, and `opaque_example_id`. The baseline's
actual native execution establishes every prior positive; supplied grades do not.
The reader authenticates opaque execution references against current native
producer records. Child records bind arm/case, raw source, shared parent, reset,
implementation identity, request, job/PID and observation time. Eval does not
import a producer extension or infer authorization from these records.

Each reserved first answer receives one actual native evaluation with the pinned
suite. Exact delivery replay returns its sealed vector; replacements and retries
cannot overwrite a failed or unknown first answer. Scoring waits for all immutable
vectors and counts fully passing cases. Pending, missing or inconsistent native
evidence remains unassessed. Failed examples without proven expectation-failure
provenance remain unassessed; infrastructure exceptions and unavailable
verification cannot score as behavioral losses. Public scores omit source and
origin identities.
Only after score persistence can the reveal be checked against its original
commitment and private execution records. A win requires strict superiority over
every comparator and no lost prior positive. Equal totals or equivalent
implementations tie; regression loses. Early disclosure invalidates blinding.
Comparison outcomes never approve, publish or adopt code.

Schema 2 uses the same private comparison store with a previously sealed
`BehaviorContract` definition. `common_pins` contains its `evaluator_ref` and an
`arm_commitments` map from opaque arm IDs to separate `implementation_ref` and
`source_set_digest` commitments. The plan repeats the exact frozen cases, a
complete balanced order, the salted origin commitment and a positive
`minimum_lead`. An Exec-backed frozen definition is required for this panel.
`evaluate_check_observations(plan_id:, arm_id:, case_id:, observation_refs:)`
consumes the already committed, ordered native observations. The existing
independent material reader and behavior comparator verify each input, output,
runtime and start identity; Eval does not run the implementation again. A paired
case contributes one vector and two distinct starts. Every declared vector must
be sealed before scoring or reveal. The reveal binds both the originating
implementation and produced source-set digests. Equivalent implementations tie,
a protected loss vetoes a lead, and a strict lead below `minimum_lead` reports
`margin_missed`. This optional panel does not change schema-1 enrollments.

When the admitted batch verifier reads candidate source as data and owns its
public-interface invocation, select the actual operation with
`Legion::Extensions::Eval::Helpers::SpecRunner.for_batch_verifier`. It preserves exact `generated.rb` bytes but
does not auto-require that file in the RSpec grading process. Native evidence
adds `candidate_delivery: 'inert_file'`; default SpecRunner loading is unchanged.
Constructor or job payload delivery flags do not select this operation. The
calling producer must still authenticate scope, admission, first attempt and
the approved verifier before constructing it. This is data delivery, not an
authorization grant or OS separation boundary.

For a canonical multi-file snapshot, use
`SpecRunner.for_inert_snapshot(source_snapshot: ...)`. It stages the pinned
target, read-only dependencies and setup as data without preloading them,
adding their libraries to the verifier load path, or executing setup.
`GROWTH_CANDIDATE_A` identifies the staged target. Native evidence carries
`candidate_delivery: 'inert_snapshot'` and the canonical source digests.
Only the trusted verifier may choose this factory; it must execute candidate
public calls through a separate isolation boundary. Existing canonical
preloading and batch delivery retain their original semantics.

Private authenticated controller records require a separate execution boundary
that denies candidate access to controller records and sealed oracles. A temporary
directory, private HOME and Open3 alone do not provide that boundary. The API does
not certify an untrusted experiment's admission, isolation, serving revision or
budget. Separate `extensions.eval.comparison` bounds limit arms, cases, input and
record bytes without changing ordinary review policy.

LLM output evaluation framework for LegionIO. Provides LLM-as-judge and code-based evaluators for scoring LLM outputs against expected results, with per-row results and summary statistics.

## Overview

`lex-eval` runs structured evaluation suites against LLM outputs. Each evaluation takes a list of input/output/expected triples, scores them with the chosen evaluator, and returns a result set with pass/fail per row and an aggregate score.

## Installation

```ruby
gem 'lex-eval'
```

## Usage

```ruby
require 'legion/extensions/eval'

client = Legion::Extensions::Eval::Client.new

# Run an LLM-judge evaluation
result = client.run_evaluation(
  evaluator_name: 'accuracy',
  evaluator_config: { type: :llm_judge, criteria: 'factual correctness' },
  inputs: [
    { input: 'What is BGP?', output: 'Border Gateway Protocol', expected: 'Border Gateway Protocol' },
    { input: 'What is OSPF?', output: 'Open Shortest Path First', expected: 'Open Shortest Path First' }
  ]
)
# => { evaluator: 'accuracy',
#      results: [{ passed: true, score: 1.0, row_index: 0 }, ...],
#      summary: { total: 2, passed: 2, failed: 0, avg_score: 1.0 } }

# Run a code-based evaluation
client.run_evaluation(
  evaluator_name: 'json-validity',
  evaluator_config: { type: :code, checks: [{ type: :json_valid }] },
  inputs: [{ input: 'parse this', output: '{"valid": true}', expected: nil }]
)

# List built-in evaluator templates
client.list_evaluators
```

## Evaluator Types

| Type | Description |
|------|-------------|
| `:llm_judge` | Uses a running `legion-llm` service to judge output against a template or supplied criteria |
| `:code` | Applies the configured `regex`, `keyword_contains`, `min_length`, `max_length` or `json_valid` checks |

The judge requires a completed structured response with a normalized score,
a boolean decision and an explanation. If the output, a required reference
or a valid judgment is missing, the row fails with `score: 0.0` and
`reason: :unverified_judgment`. A missing or empty list of code checks
also fails the row with `reason: :unverified_checks`.

## Built-In Templates

12 YAML evaluator templates ship with the gem and are returned by `list_evaluators`:

`hallucination`, `relevance`, `toxicity`, `faithfulness`, `qa_correctness`, `sql_generation`, `code_generation`, `code_readability`, `tool_calling`, `human_vs_ai`, `rag_relevancy`, `summarization`

## Annotation Queues

Human-in-the-loop annotation uses genuine named Data models in the explicitly
selected native Local SQLite store. Loading Eval does not select a store or
register its annotation migration. Select the original file and check the
actual current path before enabling this schema; `Local.setup` keeps an already
connected store. Eval never shuts down or retargets another owner's store.

```ruby
require 'legion/data/local'

annotation_database = '/absolute/path/to/original-annotations.sqlite3'
Legion::Data::Local.setup(database: annotation_database)
raise 'A different Local store is active' unless Legion::Data::Local.db_path == annotation_database

Legion::Extensions::Eval::Helpers::AnnotationSchema.create_tables
client = Legion::Extensions::Eval::Client.new

client.create_queue(name: 'review', description: 'Manual review queue')
client.enqueue_items(queue_name: 'review', items: [{ input: 'q', output: 'a' }])
client.assign_next(queue_name: 'review', annotator: 'alice', count: 5)
client.complete_annotation(item_id: 1, label_score: 0.9, label_category: 'correct')
client.queue_stats(queue_name: 'review')
client.export_to_dataset(queue_name: 'review')
```

`Client.new(db: ...)` and `AnnotationSchema.create_tables(database_object)` now
raise an explicit migration error. Existing table names, fields and row IDs are
retained when the original SQLite file is selected. The named-model API requires
Data's current-store `Model::Local.on` support; an unavailable operation is not
replaced with a different database. Other adapters and simultaneous independent
stores need their owner's migration plan before changing an installed client.

Each client keeps its originally selected file. A different active store refuses
the operation. Assignment conditionally claims only still-pending original rows.
Batches do not use transactions: a returned `incomplete: true` retains already
written records and reports acknowledged IDs. On an uncertain write, `enqueued`
is unknown and `confirmed_enqueued` counts only acknowledged records. Inspect
that original store before deciding what remains; Eval never retries or rolls
back the batch automatically.

## Agentic Review

AI-reviews-AI with confidence-based escalation:

```ruby
client = Legion::Extensions::Eval::Client.new
result = client.review_output(input: 'question', output: 'answer')
# => { confidence: 0.92, recommendation: 'approve', issues: [], explanation: '...' }

result = client.review_with_escalation(input: 'q', output: 'a')
# => { action: :auto_approve, escalated: false, ... }  (approve at 0.9 or higher)
# => { action: :light_review, escalated: true, priority: :low, ... }  (revision or moderate confidence)
# => { action: :full_review, escalated: true, priority: :high, ... }  (reject or confidence below 0.6)
```

The reviewer evaluates only the supplied input and output. It cannot start
another tool call or debate. `review_experiment` compares the two
recommendations first. An approval outranks a revision, and a revision
outranks a rejection. Equal non-approvals tie. For two approvals,
`review.experiment_tie_margin` controls when confidence breaks a tie.
The returned `delta` is always the first confidence minus the second.
Its sign alone cannot identify the winner. A missing review produces no
winner. A comparison never authorizes execution or deployment.

## Generated code review

Mind Growth and the Codegen subscriber call `Legion::Extensions::Eval::Runners::CodeReview.review_generated`.
Only an `approve` verdict returns `passed: true`. A reviewer can be highly
confident that a proposed change needs revision or rejection.

The host keeps its existing `codegen.self_generate.validation` controls.

- `llm_review: true` requires a completed structured review. Invalid or unavailable responses block approval. Set it to `false` to omit the model stage.
- `review_k` defaults to a single review. A larger panel requires all responses and a majority of approvals. A tie requests revision. A majority of rejections rejects the proposal.
- `quality_gate.enabled: true` requires an available, passing Factory quality gate. Set it to `false` to skip the stage. An installed gate with no explicit switch retains its advisory score.
- `run_specs: true` requires a verified result for a supplied spec. Mind Growth passes `spec_code: nil` and runs its project checks separately.

Install Factory 0.1.9 or later before deploying Eval 0.3.27 with a required
quality gate. Absent tests and omitted model reviews have `nil` scores and
contribute no weight. A measured zero retains its weight. A required gate
must confirm the exact scores used for a partial review. A failing supplied
suite stops review before scoring when `run_specs` is enabled.

With the default weights, successful syntax and security checks plus a
0.6 review and no supplied tests score 0.8769. A 0.9 threshold requests
revision. This preflight does not establish that the project tests passed.

`extensions.eval.review` in Legion Settings supplies the approval minimum
(`minimum_confidence`, 0.5), escalation thresholds (`light_review_confidence`,
0.6 and `auto_approve_confidence`, 0.9) and `experiment_tie_margin` (0.05).
Evaluation returns a decision to its caller. It does not enable code generation
or deploy a proposal.

### Explicit local spec execution

For code and tests approved for the calling operation, supply the actual native
spec execution service to a local client. The operation must also set
`codegen.self_generate.validation.run_specs` to `true`.

```ruby
runner = Legion::Extensions::Eval::Helpers::SpecRunner.new(evidence: true)
local = Legion::Extensions::Eval::Client.new(spec_runner: runner)
result = local.review_generated(
  code: 'module ArithmeticFixture; def self.double(value) = value * 2; end',
  spec_code: "RSpec.describe(ArithmeticFixture) { it('doubles') { expect(described_class.double(4)).to eq(8) } }"
)
result.dig(:stages, :specs)
```

Configure the actual spec runner with `evidence: true` to also receive
`stages[:specs][:evidence]`. It contains opaque example IDs and statuses,
reconciled counts (`examples`, `passed`, `failures`, `pending`, and suite
`errors`), the actual child PID and exit code, and SHA256 digests of the code,
suite, native report, and evidence. IDs stay stable for the same suite and
native RSpec example across source variants. Descriptions, exceptions, expected
values, file paths, and source text are omitted. Runner arguments cannot enable
this option. Evidence does not change the existing pass rule or authorize execution.

For a deterministic measurement without model review or an approval verdict,
call `local.evaluate_behavior(code: code, spec_code: specs)` on the same configured
client. It returns only `passed` and actual `stages` (plus a refusal `reason`
when admission fails). It requires the operation's `run_specs: true` switch and
always runs the existing syntax and security checks before the spec runner.
Legacy `trusted_specs`, `spec_evidence` and `source_snapshot` client options remain
accepted as data but do not create a spec operation or grant execution.
A behavioral pass grants no approval; `review_generated` retains its existing policy.

For an evidence-aware model review, construct the client with
`measured_review_context: true`. Use an evidence-enabled spec runner; this adds
`native_measured_stages` to the existing `context` immediately before model review.
Only actual stage pass flags, exit code, and sanitized execution evidence enter
that field. Test bodies, expected values, descriptions, and error details are omitted.
The complete code and all existing review and approval controls remain unchanged.
Other supplied context remains caller data; the host must bind source changes,
assembly boundaries, and dependency versions to authentic artifacts. Runner arguments
and truthy strings cannot enable this option.

### Canonical source snapshots

An authorized local spec operation can test a raw production file at its canonical
`lib/...rb` path instead of mixing it with a test bootstrap in `generated.rb`:

```ruby
snapshot = {
  target_path: 'lib/example/target.rb',
  readonly_sources: {
    'lib/example/context.rb' => { source: approved_context_code, sha256: approved_context_sha256 }
  },
  setup: { source: approved_dependency_setup, sha256: approved_setup_sha256 }
}
runner = Legion::Extensions::Eval::Helpers::SpecRunner.new(evidence: true, source_snapshot: snapshot)
local = Legion::Extensions::Eval::Client.new(spec_runner: runner)
result = local.evaluate_behavior(code: raw_target_code, spec_code: approved_specs)
```

Context and setup are optional. Snapshot blobs are copied and checksum-checked at
construction; a checksum identifies bytes and does not grant approval. Paths must
be canonical relative lowercase Ruby paths under `lib/`; traversal, absolute paths,
duplicates, and extra load-path options are refused. Runner arguments cannot enable
the mode. The controller never loads the supplied source or changes its load path.

The trusted snapshot may also supply a `child_settings` hash. The loader seeds
these Legion settings in the child before setup registers its defaults. For
example, `child_settings: { extensions: { example: { enabled: false } } }`
preserves a boolean `false` without changing the controller or setup file.
The loader digest covers these settings. Only supply nonsecret configuration
that the code under test may read.

The child receives only its private `lib` search path. A separate setup file runs
before an ordinary require of the raw target. Setup must contain only approved
dependencies and fixtures; preloading any staged feature is refused. The loader
also refuses a staged feature resolved from another location. Target and context
copies are readonly, and their bytes, setup, loader, and spec are checked before and
after execution. Native evidence adds `source_snapshot` with the canonical target,
per-path source digests, and separate setup/loader digests. `code_sha256` continues
to identify the actual submitted target. Complete raw code remains the review input.
The existing flat mode, required checks, approval policy, and first-party-fixture-only
execution boundary remain unchanged.

The client runs the complete fixture suite in a private temporary directory
using the active, locked Bundler project with RSpec installed. It gives the
child a separate process group, a temporary home and an explicit environment.
Only a zero exit with a matching report, at least one passed example and no
failures or suite errors passes this stage. Pending examples alone earn no credit.
In `extensions.eval.review`, `spec_timeout_seconds` defaults to 30 and
`spec_output_bytes` defaults to 1,048,576 per file. A timeout terminates the
process group and waits for its leader to exit.

This runs Ruby with the local user's permissions. **Use only trusted fixtures.**
Messages, runner arguments and model output cannot opt in. If a supplied spec
requires execution, the runner module and default client request revision
without starting a child.

## GitHub technical evaluation

The `Legion::Extensions::Eval::Canary` component handles one registered operation,
`Legion::Extensions::Eval::Canary::Runners::Technical.evaluate_change`.
It defaults on; set `extensions.eval.canary.enabled: false` to opt out. Create the `github.technical.eval`
relationship, including active Data rows for extension `eval_canary`, runner
namespace `Legion::Extensions::Eval::Canary::Runners::Technical`, and function
`evaluate_change`, before delivering technical events. The reference Legion
host does not LexRegister in-gem submodule runners, so these rows are a host
registration prerequisite. The findings reader also requires the
lex-tasker `fix/tasker-runtime-compatibility` persistence changes (task.failed/
task.skipped statuses and the task `results` column); without them it returns
an explicit `task_results_unavailable` status rather than an empty success.
The reference host's submodule loader does not consult `data_required?` or
`enabled` before starting this consumer; newer hosts may gate it. The default
HTTP route is `POST /api/extensions/eval_canary/runners/technical/evaluate_change`;
there is no MCP tool. The other Eval runners retain their existing local policy.
An explicit false override disables the component.

The same destination can receive an existing ordinary `chain` relationship with
the exact registered collector and Eval endpoints, an active non-null chain and
`allow_new_chains: false`. Its tracked child must retain the canonical saved
dispatch, original collector result, original invocation arguments and matching
task, parent/master, tenant, chain and relationship identity. Caller arguments
cannot replace this evidence. Eval preserves the specialized historical reader;
it does not install, convert, activate or replay any relationship or pending job.

Configured condition/mapping stages must preserve the original canonical
container and rules while delivering the complete unchanged collector receipt
as final arguments. A flat or conflicting snapshot, incompatible mapping or
child still queued for a stage is refused. Required managed-binding metadata is
not downgraded to ordinary work. These checks establish data assessment, not a
managed-operation admission or broker publication receipt.

Quiet collector polls omit the required `repository` argument. The workflow
owner must preserve its declared eligibility condition before submitting an Eval
child; neither Tasker nor Eval invents a technical feed filter from the edge name.

The parent `extensions.eval.enabled` switch may be omitted. Setting it to
`false` overrides the canary opt-in. Disabling either switch skips assessment
with `task.skipped` and returns `{ success: false, findings: [], reason: :disabled }`
from `technical_findings` before accessing Data or checking origin.

The GitHub collector supplies one public issue or merged change per task.
Eval checks the recorded parent, tenant, function, relationship and original
arguments before rating the required checks on that change's PR head.

| Recorded evidence | Child status | Score |
| --- | --- | --- |
| All required checks passed | `task.completed` | 1.0 |
| Completed checks include a failure | `task.failed` | 0.0 |
| Open issue, absent or incomplete evidence | `task.skipped` | None |

These scores describe the check results. They do not establish that the
change solved every linked issue. The local reader rechecks the recorded
results and returns each distinct event once within its bounded window.
When supplied, `check_history` retains failure and recovery records for the
same check and workflow. `issue_links` retains the observed closure and
reopening history. Both preserve the collector's completeness flags.
Missing or malformed history never supplies credit for an earlier result.
`since` filters task receipt time. The reader examines up to `history_limit`
recent task records (512 by default). Within that window it returns findings
newest GitHub event first, using `occurred_at` and then the task ID for ties.
This keeps older changes collected last during backfill from displacing
recent events at the requested `limit`. Supply the configured tenant exactly,
including `nil` for an unpartitioned host. The `title_bytes` default limits
the untrusted label to 200 bytes.

```ruby
report = client.technical_findings(tenant_id: tenant_id, since: Time.now.utc - 3600, limit: 10)
```

Each returned finding has an `origin_status` of `screened` or `unverified`.
This describes GitHub's source screening separately from the check grade.
For independent learning, request the latest screened sources explicitly.

```ruby
sources = client.technical_findings(tenant_id: tenant_id, since: Time.now.utc - 3600, limit: 10, independent_only: true)
```

Within the same bounded window Eval chooses the newest revision per source
before screening, then applies `limit`. A newer unverified revision excludes
older revisions of that source. The collector's parent and Eval's result must
agree. When GitHub's origin reader is already loaded, its current local policy
must also permit the event. Only that reader can confirm legacy pairs where
both records predate screening. Missing, inconsistent or inconclusive evidence
leaves the original grade available for review. Reads never fetch GitHub data
or update the stored tasks.

## Independent fixture comparison

Use the local client for the isolated timer and settings regression.
Pass three maps from approved relative paths to complete Ruby source text.
Keep the reviewed fix separate until the candidate is final.

```ruby
comparison = client.compare_fixtures(before: original, candidate: proposed, reference: reviewed)
comparison.fetch(:candidate).fetch(:checks)
```

The same static checks apply to all three maps. They cover file scope,
Ruby syntax, existing examples and their surrounding setup, inert actors
and scoped settings. The report includes per-file digests. It recognizes
constructor-free receivers or an inert timer factory. An absent-directory
example must also rule out the host's default directory. Returning a nil
setting by itself leaves that directory available to the loader.

`verified` describes whether the original fails at least one isolation
check and the reviewed control passes every check. A single timer or
directory regression is enough. The comparison reports `success: true` only
for a passing candidate with verified controls. A measured failure has
status `:failed`. Missing or non-text sources, invalid controls and overlapping
settings stubs are `:unassessed`. A hook argument or local variable named
`agents_dir` does not establish a read of the fixture directory.
This is a conservative check for the supported fixture patterns. It
cannot establish runtime correctness. `executed` remains false and no
proposal receives deployment approval.

### Attach an independent host observation

Only a local operator can supply `fixture_measurements` when constructing
the client. Use trusted readings from two fresh, isolated instances of the
same host version. Use a nil configured agents directory in both. Leave
the first default directory empty and place one inert definition in the
second. Record the actual number loaded in each case. Never execute a
proposed fixture to obtain these readings.

```ruby
readings = Legion::JSON.load(File.binread(measurement_file))
observer = Legion::Extensions::Eval::Client.new(fixture_measurements: readings)
report = observer.compare_fixtures(before: original, candidate: proposed, reference: reviewed)
```

Each reading contains only `host_version`, `configured_directory`,
`default_definition_count` and `observed_count`. Eval accepts the pair
from this trusted caller without starting a host process. If the counts
rise from zero to one and the sole failed check is the corresponding
unguarded empty-directory assertion, the report includes a
`counterexample` with the observed input, counts and an evidence ID.
The observation describes the host loader. It cannot change a grade,
authorize another attempt or establish how the proposed source runs.

### Verify a missing public method or required keyword

When a caller uses a missing method, a local reviewer can check one
proposed repair against the real Ruby interface. First establish the
receiver type and reproduce the failure with trusted code. Keep the
expected method and the positive control outside the generation request.
After the candidate is saved, select the call by its relative path,
one-based line number and local variable or accessor name.

```ruby
path = 'lib/label.rb'
contract = { path: path, line: 2, receiver: :label, method: String.public_instance_method(:empty?) }
reviewer = Legion::Extensions::Eval::Client.new(public_interface: contract)
report = reviewer.compare_fixtures(
  before:    { path => "def blank(label)\n  label.is_empty\nend\n" },
  candidate: { path => "def blank(label)\n  label.empty?()\nend\n" },
  reference: { path => "def blank(label)\n  label.empty?\nend\n" }
)
report.fetch(:candidate).fetch(:checks)
```

Only the local constructor accepts this contract. The reviewer must
supply a public `UnboundMethod` from a trusted class. Eval never resolves
a class name from the proposed source, calls the method or runs the Ruby.
For a missing member, Eval also recognizes a missing zero-argument
accessor followed by one operation. The replacement
must call the approved public method directly with the original arguments.
Prism checks the argument syntax, positional count and keyword names.
All source outside the selected call and all other files must stay intact.

For an existing member, Eval 0.3.28 also checks one omitted required
keyword. Use the same local contract and supply an independent reference
that forwards a required caller parameter directly. The call must be the
only statement in the method, with a required receiver parameter and
only local reads or literals as existing inputs. For example, a reviewer
can establish that `reader.fetch(limit: limit)` needs `tenant_id: account`.
Forwarding a different value fails the check. Changing the receiver,
operation, existing inputs or surrounding source leaves it unassessed.

This check is limited to single-line statements with an ordinary dot
receiver. Keep dynamic dispatch, forwarded arguments, blocks, native
methods with unknown arity and behavior defects in existing methods under
separate review. A passing result establishes a static interface match.
Runtime behavior and deployment still require independent verification.

For a local public-call comparison with a single read-only declaration file,
an operator can supply independent measurements taken on the trusted
implementation. Use only preselected public methods and synthetic input.
Pin the implementation, probe and observations in the probe digest.

```ruby
require 'legion/extensions/eval/helpers/interface_evidence'
evidence = Legion::Extensions::Eval::Helpers::InterfaceEvidence.new(
  caller_sha256: Digest::SHA256.hexdigest(original.fetch(path)), declarations: declaration_bytes,
  probe_sha256: probe_digest, readings: observations
)
raise 'Unsupported evidence' unless evidence.id
reviewer = Legion::Extensions::Eval::Client.new(public_interface: contract, fixture_measurements: evidence)
```

Each key in `observations` is a trusted public `UnboundMethod` on the same
class. Each value supplies the same set of approved metric names with
unsigned 32-bit counts. Use short lowercase identifiers only, without
source text or method names. The operator verifies the measurements and
their domain limits before constructing the evidence. Eval checks the
actual signature against the supplied declaration and uses the first
differing metric in alphabetical order. No operation or candidate runs.

On a failed comparison, the optional `counterexample` contains only the
approved evidence ID and a bounded observation. It distinguishes a measured
operation mismatch from a changed literal or unsupported arguments. Unknown
or ambiguous cases keep the ordinary grade without an explanation. This
does not change the public rubric, control identity or permission to run.

`client.comparison_contract(method: 'static_public_interface')` returns
the four check names and their descriptions. Use `static_fixture_checks`
for the original five fixture checks. Unknown methods return `nil`.

### Offer a measured method list

Eval 0.3.24 adds an opt-in preview for callers that restrict a repair to
one method name. `evidence.member_choices` returns the loaded class name
and the sorted names of its measured public methods. It returns `nil` for
invalid evidence or a method that has been replaced or hidden. Counts,
metric labels and the expected result stay with the reviewer.

```ruby
table = Legion::Extensions::Eval::Helpers::InterfaceEvidence
choices = evidence.member_choices
raise 'Unsupported declaration' unless table.declared_choices?(declarations: declaration_bytes, choices: choices)
```

The declaration check reads source with Prism without loading the class
or executing a method. It checks a nonempty, sorted list of distinct names
against one named class. A declared subset can pass this check. Before
admission and grading, the host must independently match the entire list
against the approved measurements and verify the evidence ID. Listing a
name does not authorize a change or prove an outcome.

### Measure a supported call with the wrong behavior

Eval 0.3.23 adds a separate local comparison for a direct, declared call
that accepts the original arguments but produces the wrong result. Before
the attempt, pin the independent evidence ID and check that the approved
operation is the only measured operation with the required counts.

```ruby
reviewer = Legion::Extensions::Eval::Client.new(
  comparison: 'measured_public_interface', public_interface: contract,
  fixture_measurements: evidence, measurement_id: approved_id
)
result = reviewer.compare_fixtures(before: original, candidate: proposed, reference: reviewed)
```

Use the same approved evidence ID when checking a revision. A changed
method, stale source, missing reading or indistinguishable expected result
withholds credit. Two unsuccessful alternatives may share a reading.
The reviewer cannot distinguish those alternatives on that metric.
Supply representative independent probes and check held-out behavior
separately. Eval validates the binding and signatures. The operator
remains responsible for the authenticity and coverage of the observations.
This contract never runs a proposal or invokes a named method.

### Check what a revision preserved

Add `retain_checks: true` to the local measured client above to get
`result[:measures]` for the operation the candidate actually chose.
`retain` lists the matching counts. Each entry in `repair` has an
`expected` and an `observed` count. The report omits other operations,
and the original verdict and counterexample stay unchanged. Missing
evidence, changed arguments or invalid controls yield no measures.

```ruby
evidence_type = Legion::Extensions::Eval::Helpers::InterfaceEvidence
changes = evidence_type.measure_changes(
  before: initial[:measures], after: revision[:measures]
)
```

The result groups metric names under `retained`, `resolved`, `regressed`
and `unresolved`. A revision can fix one count and break another while
both attempts still fail. Incompatible observations return `nil`.
When restoring reports, validate their shape with
`evidence_type.valid_measures?(measures:, failures:)`. Separately
check each receipt against its approved evidence ID and candidate.
Counts alone cannot authenticate a receipt or award credit.

### Restore independent measurements for a local review

Eval 0.3.26 lets a trusted operator prepare the controls before an attempt.
The local reviewer pins the exact document bytes and case separately from
the proposed edit. Check that approval on every read. Keep the document,
returned control and reference outside the model input and task output.

The document has six fields. Use a separate set of observations for each
profile, measured on the trusted implementation before seeing a proposal.

| Field | Required value |
| --- | --- |
| `case_id` | Identity of the approved original task |
| `receiver` | Ruby receiver name at the approved call site |
| `implementation_sha256` | SHA-256 of the single local Ruby file defining the measured public methods |
| `reference_sha256` | SHA-256 of the complete independently reviewed caller after the one permitted method change |
| `primary` | Original `probe_sha256`, required counts under `expected` and measured counts by operation under `readings` |
| `held_out` | A distinct probe digest and the same three fields for the independent check |

Each profile covers every approved operation, including the original.
All operations in a profile must report exactly its declared metrics.
Both profiles must independently identify the same unique result. The
original must fail. The reviewer supplies the approved public method
list and the primary evidence ID from the original measurement.

```ruby
control = Legion::Extensions::Eval::Client.new.measurement_control(
  document: Legion::JSON.load(approved_bytes), case_id: case_id,
  sources: original, location: location, choices: evidence.member_choices,
  measurement_id: evidence.id
)
```

An unavailable or conflicting control returns `nil`. Keep the case
unassessed. Otherwise pass `control.public_interface` and
`control.fixture_measurements` to the measured client above, then use
`control.reference` with `compare_fixtures`. Only an already loaded class
whose public signatures match the approved declarations can qualify.
Eval never loads the submitted source or invokes any selected operation.
The operator remains responsible for authentic observations and a
representative independent check.

Screened technical-change paths retain their complete structural projection regardless
of the component name. Eval consumes the collector's provenance and removes path
metadata on a real provenance downgrade; path spelling does not change CI grades.

The existing implicit fixture comparison and candidate environment aliases remain
for current consumers until their actual input and frozen-suite cutover is
reconciled. Schema-1 comparison records keep their original bytes, criteria,
first attempts and replay identities.

## Independent recorded-data assessment

Schema 2 compares previously observed data with independently supplied expected
values. It does not invoke source, RSpec, a shell, a model or the predictor again.
The generic calculation and local record helpers need no Developer, GAIA, Growth
or Synapse installation. Managed project custody is an optional receiver contract;
its relationships remain inactive until the actual compatible owners are deployed.

`BehaviorComparison.evaluate(definition:, observations:, expected:)` accepts the
following finite data projection. The complete frozen definition also retains its
scope, behavior, parent or evidenced absence, policy, verifier, public-input,
expected-data, control and reset commitments.

```ruby
definition = {
  schema_version: 2,
  obligations: [{ id: 'required-fields', case_id: 'case-one', required: true }],
  protected_check_ids: [],
  cases: [{ case_id: 'case-one', comparator: { type: 'exact_set' },
            public_input_refs: [input_reference], prior_positive_check_ids: [] }]
}
observations = [{ case_id: 'case-one', public_input_ref: input_reference,
                  execution_ref: original_exec_start_id, output: ['owner', 'region'] }]
expected = { 'case-one' => [['region', 'owner']] }
```

Each unique frozen obligation earns at most one check. `exact_object` compares
JSON types, complete object keys and values, and ordered arrays. Integer and
Float values remain distinct. Optional `signed_zero_pointers` uses JSON pointers
to preserve a declared zero sign. `exact_set` compares complete sets of unique,
nonblank strings. Duplicate output members fail.

`invariant_pair` binds two ordered public inputs and distinct original observations.
Both independently expected outputs must match, followed by the declared
`relation`: `equal`, `set_equal` or `numeric_affine`. A relation names `left` and
`right` JSON pointers. The affine relation also declares finite `multiplier` and
`offset`, and checks `right = left * multiplier + offset` without a tolerance or
executable expression. Missing pointers, unknown operators, invalid controls and
incomplete evidence are unassessed; complete wrong answers fail.

An `execution_ref` identifies a genuine parent-observed Exec start. External
predictions instead retain their original observation and consumption references,
with no invented child, runtime or task identity. Expected values and provenance
remain inspectable ordinary evaluation material while staying outside the
candidate's actual authoring and execution inputs.

An external prediction can name ordinary immutable output material with
`output_ref`; its existing `output_digest` binds those exact JSON bytes. The
configured reader resolves that pair and the separate consumption pair under
the same scope. Managed custody supplies a native task identity only from the
actual completed producer effect. Generic configured readers can retain their
existing authenticated output metadata contract when no `output_ref` is given.
When the same producer commits output or consumption material and its receipt,
its completed effect can name the prediction receipt; the reader verifies those
sibling materials through the receipt's exact commitments. Grade must declare
all required material refs. Imported evidence without authenticated source
operation provenance remains unassessed.

Initial evidence can retain the project owner's authenticated original
`native_task_ref`, `function_id`, `scope_ref`, `input_ref`, `input_digest` and
`source_operation` metadata. This keeps the actual recording function separate
from the domain's producer label and requires that label to match the prediction.
Independent source identity uses the actual native task, function and scope;
renaming a label cannot make the same producer independent. A managed project
operation retains its existing `operation_id` and input commitment.

Construction can commit a separate `implementation` material while its effect
names the original `project_candidate` receipt. Eval verifies that candidate's
exact implementation reference/digest, original request and source manifest,
complete applied source bytes and producing Task/Function/effect before accepting
the sibling. A label alone supplies no evidence. Normal Exec receipt validation
and independent comparison still determine the assessment.

Local `BehaviorContract` callers select their configured record root and reader
explicitly. Managed jobs use only the server's optional `comparison_root`, scoped
by the verified native tenant, scope and operation. An absent configured owner
returns `evaluator_unavailable`; a job cannot choose a path or alternate store.

A fleet freeze also commits its original authenticated definition and identity as
immutable material at the existing Developer owner. A different daemon grades
that exact reference and digest through the shared material owner, including when
the originating daemon is offline. A local file alone does not establish fleet
availability. Grade never re-freezes a definition or reconstructs missing source
provenance. The selected receiver therefore requires access to the same existing
Developer custody records; generic local clients keep their existing dependencies.

With Developer 0.1.12 or later, a Host-resolved LOCAL operation context uses the
same `LocalProjectRequest` custody owner as Developer's construction path. Fleet
contexts retain `ProjectRequest`; Eval does not convert one custody mode into the
other or create a local owner from caller data.

The managed subscription uses the native
`extensions.eval.runners.behavior.enabled` admission setting, default `true`.
`remote_invocable` controls routing separately. There is no additional behavior
enable flag, actor timer, HTTP route or MCP tool. The selected Host must honor
native actor/runner admission before subscription construction and preparation;
the published 1.9.52 development fixture establishes metadata interfaces only.
Current local Host support is qualified separately from an application gem merge.

The immutable assignment points to `definition_ref`/`definition_digest` for freeze.
The complete definition contains its original verifier reference. Grade uses
`evaluator_ref`/`evaluator_digest`, `implementation_ref`/`implementation_digest`
and ordered `observation_refs`. References never choose an adapter, credential or
record root. Source and control bytes are authenticated through original immutable
custody; reference aliases and known proposer-produced criteria remain unassessed.
No second source marker, permission record or independent-source service is used.

Developer 0.1.7 supports the known-digest material lifecycle. Lost write-ACK
recovery requires its qualified 0.1.8 output reader; an older receiver holds that
uncertainty. A negative or unassessed judgment can still be a completed material
publication. Its effect receipt binds only the actual material ACK and native
task identity, with richer JSON data remaining in the material bytes.

A terminal operation with no selected successor makes no Tasker call. A declared
successor requires Tasker's native `next_assignment` read (0.4.17 interface), the
original bound graph and the exact declared destination Function ID. Missing or
ambiguous binding retains the current material/effect and returns its specific
hold without `next` bytes or another judgment. Only the installed relationship
can dispatch the successor.

For a declared post-freeze successor, Eval adds its actual committed evaluator
reference/digest to the preassigned input. Intermediate producers must retain
that frozen identity; grade does not select another definition or manufacture one.

For a declared post-grade successor, Eval copies the immutable request's
`construction_policy`, candidate reference/digest and terminal-selection
commitments unchanged, then adds its own committed assessment reference/digest.
It does not inspect or choose a terminal target; an installed workflow consumes
the declared selection and routes the committed successor input.
Completed freeze and grade results expose any supplied commitments unchanged
alongside their actual evaluator or assessment pair for relationship predicates.

Pinned review qualification also depends on the actual Legion LLM contract.
Published core LLM 0.16.41 forwards structured helper options, but its request
normalizer does not enforce the instance/maximum-attempt pins and its structured
result omits serving metadata. Its ordinary `valid`/`data` grades remain usable;
it does not qualify a pinned logical review. Such calls remain refused on the
legacy producer; compatible qualified native producers can use the logical
contract above. This establishes no physical-submission or fleet guarantee.
Existing stored grades and receipts are preserved as historical evidence; this
change neither regrades them nor turns requested controls into execution proof.

## Development

The ordinary development bundle uses released Data 1.11.26, Exec 0.1.25 and
Host 1.9.52 interfaces. The optional native custody lane selects immutable
Developer 0.1.8 and compatible GitHub source checkpoints; Developer's actual
dependency requires published Exec 0.1.27 in that lane. These are test-only
inputs, with no reverse runtime application dependency. Candidate execution
requires the native macOS seatbelt runtime. Linux verifies refusal when isolation
is unavailable; the native macOS matrix runs the full suite with the real boundary.

```bash
bundle install
mkdir -p tmp
bundle exec rspec --format json --out tmp/rspec_results.json --format progress --out tmp/rspec_progress.txt
bundle exec rubocop -A
```

## License

MIT
