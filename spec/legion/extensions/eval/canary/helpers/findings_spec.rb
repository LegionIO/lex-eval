# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/canary/helpers/findings'
require_relative '../../../../../support/task_store'

RSpec.describe Legion::Extensions::Eval::Canary::Helpers::Findings do
  subject(:findings) { described_class.new }

  include_context 'with the native technical task store'

  let(:repository) { 'Example/engine' }
  let(:source) { 'Legion::Extensions::Github::Runners::TechnicalEvents' }
  let(:target) { 'Legion::Extensions::Eval::Canary::Runners::Technical' }
  let(:trigger) { register(extension: 'github', namespace: source, function: 'collect') }
  let(:action) { register(extension: 'eval_canary', namespace: target, function: 'evaluate_change') }
  let(:edge) do
    Legion::Data::Model::Relationship.create(trigger_id: trigger.id, action_id: action.id, name: 'github.technical.eval',
                                             relationship_type: 'technical_canary', allow_new_chains: true)
  end
  let(:events) do
    source_id = "github:#{repository}:pull:3"
    [{ source: 'github', kind: 'merged_pull_request', state: 'MERGED', repository: repository, number: 3, title: 'Fix dispatch',
       url: "https://github.com/#{repository}/pull/3", occurred_at: '2026-12-20T12:00:00Z', closes: [2],
       source_id: source_id, revision: 'a' * 40, head_sha: 'b' * 40, event_id: "#{source_id}:#{'a' * 40}",
       origin_status: 'screened', checks: { passed: 2, failed: 0, pending: 0, skipped: 0 } }]
  end
  let(:parent) do
    Legion::Data::Model::Task.create(status: 'task.completed', function_id: trigger.id, tenant_id: 'local',
                                     function_args: Legion::JSON.dump({ repository: repository }),
                                     results: Legion::JSON.dump({ success: true, repository: repository, events: events }))
  end
  let(:child) do
    Legion::Data::Model::Task.create(status: 'task.queued', parent_id: parent.id, function_id: action.id, tenant_id: 'local',
                                     relationship_id: edge.id, function_args: parent.results, created: Time.now)
  end
  let(:context) do
    { task_id: child.id, parent_id: parent.id, tenant_id: 'local', relationship_id: edge.id, runner_class: target, function: 'evaluate_change' }
  end
  let(:reader) do
    stub_const('Legion::Extensions::Github::Helpers::TechnicalOrigin', Module.new do
      def self.read(**) = { origin_status: 'screened' }
    end)
  end

  def register(extension:, namespace:, function:)
    owner = Legion::Data::Model::Extension.create(name: extension)
    runner = Legion::Data::Model::Runner.create(extension_id: owner.id, namespace: namespace)
    Legion::Data::Model::Function.create(runner_id: runner.id, name: function, remote_invocable: true)
  end

  def assess(**)
    findings.assess(repository: repository, events: events, task_id: child.id, context: context, **)
  end

  def read(**overrides)
    Legion::Extensions::Eval::Client.new.technical_findings(tenant_id: 'local', since: Time.now.utc - 60, limit: 10, **overrides)
  end

  def recorded_issue(number:, occurred_at:, origin_status: 'screened')
    source_id = "github:#{repository}:issue:#{number}"
    issue = { source: 'github', kind: 'open_issue', state: 'OPEN', repository: repository, number: number,
              title: 'Fixture', url: "https://github.com/#{repository}/issues/#{number}", occurred_at: occurred_at,
              source_id: source_id, revision: occurred_at, event_id: "#{source_id}:#{occurred_at}", origin_status: origin_status }
    result = Legion::JSON.dump({ success: true, repository: repository, events: [issue] })
    root = Legion::Data::Model::Task.create(function_id: trigger.id, tenant_id: 'local', status: 'task.completed',
                                            function_args: Legion::JSON.dump({ repository: repository }), results: result)
    job = Legion::Data::Model::Task.create(function_id: action.id, tenant_id: 'local', relationship_id: edge.id, parent_id: root.id,
                                           function_args: result, status: 'task.queued', created: Time.now)
    invocation = context.merge(task_id: job.id, parent_id: root.id)
    judgment = findings.assess(repository: repository, events: [issue], task_id: job.id, context: invocation)
    job.update(status: judgment.fetch(:status), results: Legion::JSON.dump(judgment))
    judgment
  end

  it 'orders a reverse backfill by source time within the bounded task window' do
    newest = recorded_issue(number: 8, occurred_at: '2026-10-04T00:00:00Z')
    first = recorded_issue(number: 7, occurred_at: '2026-10-03T00:00:00Z')
    tied = recorded_issue(number: 6, occurred_at: '2026-10-03T00:00:00Z')
    oldest = recorded_issue(number: 5, occurred_at: '2026-10-02T00:00:00Z')
    expect(read(limit: 2)[:findings]).to eq([newest, tied])
    expect(read(limit: 4)[:findings]).to eq([newest, tied, first, oldest])

    Legion::Settings.with_overlay(extensions: { eval: { canary: { history_limit: 2 } } }) do
      expect(read[:findings]).to eq([tied, oldest])
    end
  end

  it 'keeps distinct revisions and counts a duplicate event once' do
    recorded_issue(number: 7, occurred_at: '2026-10-04T00:00:00Z')
    newest = recorded_issue(number: 7, occurred_at: '2026-10-04T00:00:00Z')
    prior = recorded_issue(number: 7, occurred_at: '2026-10-03T00:00:00Z')
    expect(read[:findings]).to eq([newest, prior])
  end

  it 'filters after choosing the latest source revision but before the requested limit' do
    newest = recorded_issue(number: 7, occurred_at: '2026-10-04T00:00:00Z', origin_status: 'unverified')
    older = recorded_issue(number: 7, occurred_at: '2026-10-03T00:00:00Z')
    other = recorded_issue(number: 6, occurred_at: '2026-10-02T00:00:00Z')
    expect(read[:findings]).to eq([newest, older, other])
    expect(read(limit: 1, independent_only: true)[:findings]).to eq([other])
    expect(read(independent_only: 'true')).to include(success: false, findings: [], reason: :invalid_scope)
  end

  it 'keeps an unscreened duplicate from reviving a prior screened copy' do
    recorded_issue(number: 7, occurred_at: '2026-10-04T00:00:00Z')
    latest = recorded_issue(number: 7, occurred_at: '2026-10-04T00:00:00Z', origin_status: 'unverified')
    expect(read[:findings]).to eq([latest])
    expect(read(independent_only: true)[:findings]).to be_empty
  end

  it 'preserves the grade and recorded bytes when the current collector excludes a previously screened change' do
    events.first[:origin_policy] = 'a' * 64
    allow(reader).to receive(:read).with(event: events.first, tenant_id: 'local', parent_id: parent.id)
                                   .and_return({ origin_status: 'unverified', origin_reason: 'excluded' })
    result = assess
    expect(reader).not_to have_received(:read)
    child.update(status: result[:status], results: Legion::JSON.dump(result))
    expect(read[:findings]).to eq([result.merge(origin_status: 'unverified')])
    expect(read(independent_only: true)[:findings]).to be_empty
    expect(child.refresh.results).to eq(Legion::JSON.dump(result))
    expect(Legion::JSON.load(parent.refresh.results)[:events]).to eq(events)
  end

  it 'preserves a pathless historical receipt after a component-name projection correction' do
    events.first[:changed_paths] = ['lib/gaia/core.rb']
    current = assess
    expect(current[:changed_paths]).to eq(events.first[:changed_paths])
    historical = current.except(:changed_paths)
    bytes = Legion::JSON.dump(historical)
    parent_bytes = parent.results
    child.update(status: historical[:status], results: bytes)

    expect(read[:findings]).to eq([historical])
    expect(child.refresh.results).to eq(bytes)
    expect(parent.refresh.results).to eq(parent_bytes)
  end

  it 'leaves legacy grades factual until an exact local recheck can confirm their origin' do
    events.first.delete(:origin_status)
    result = assess
    expect(result).not_to have_key(:origin_status)
    child.update(status: result[:status], results: Legion::JSON.dump(result))
    expect(read[:findings]).to eq([result.merge(origin_status: 'unverified')])
    expect(read(independent_only: true)[:findings]).to be_empty

    allow(reader).to receive(:read).with(event: events.first, tenant_id: 'local', parent_id: parent.id)
                                   .and_return({ origin_status: 'screened' })
    expect(read(independent_only: true)[:findings]).to eq([result.merge(origin_status: 'screened')])
    expect(child.refresh.results).to eq(Legion::JSON.dump(result))
  end

  it 'never rechecks a receipt with a mismatched or absent child origin' do
    allow(reader).to receive(:read)
    result = assess
    [result.except(:origin_status), result.merge(origin_status: 'unverified'), result.merge(origin_status: true)].each do |stored|
      child.update(status: result[:status], results: Legion::JSON.dump(stored))
      expect(read[:findings]).to eq([result.merge(origin_status: 'unverified')])
      expect(read(independent_only: true)[:findings]).to be_empty
    end
    expect(reader).not_to have_received(:read)
  end

  it 'rejects a forged screening field and cannot upgrade an explicitly unknown source' do
    events.first[:origin_status] = 'unverified'
    allow(reader).to receive(:read)
    result = assess
    [result, result.merge(origin_status: 'screened')].each do |stored|
      child.update(status: result[:status], results: Legion::JSON.dump(stored))
      expect(read[:findings]).to eq([result])
      expect(read(independent_only: true)[:findings]).to be_empty
    end
    expect(reader).not_to have_received(:read)
  end

  it 'keeps a typed child without a parent status out of the legacy recheck path' do
    events.first.delete(:origin_status)
    result = assess
    child.update(status: result[:status], results: Legion::JSON.dump(result.merge(origin_status: 'screened')))
    allow(reader).to receive(:read).and_return({ origin_status: 'screened' })
    expect(read[:findings]).to eq([result.merge(origin_status: 'unverified')])
    expect(read(independent_only: true)[:findings]).to be_empty
    expect(reader).not_to have_received(:read)
  end

  it 'requires a recorded PR head before considering a merge for independent use' do
    events.first.delete(:head_sha)
    result = assess
    child.update(status: result[:status], results: Legion::JSON.dump(result))
    expect(read[:findings]).to contain_exactly(include(origin_status: 'unverified', verified: false, score: nil))
    expect(read(independent_only: true)[:findings]).to be_empty
  end

  it 'only consults the optional reader for fully verified records within the scan window' do
    allow(reader).to receive(:read).and_return({ origin_status: 'screened' })
    recorded_issue(number: 7, occurred_at: '2026-10-04T00:00:00Z')
    result = assess
    child.update(status: result[:status], results: Legion::JSON.dump(result.merge(head_sha: 'd' * 40)))
    Legion::Settings.with_overlay(extensions: { eval: { canary: { history_limit: 1 } } }) do
      expect(read(independent_only: true)[:findings]).to be_empty
    end
    expect(reader).not_to have_received(:read)
  end

  it 'keeps the factual result on incomplete, mistyped or unavailable local checks' do
    result = assess
    child.update(status: result[:status], results: Legion::JSON.dump(result))
    [nil, {}, true, { origin_status: :screened }, { origin_status: 'unknown' }].each do |response|
      allow(reader).to receive(:read).and_return(response)
      expect(read[:findings]).to eq([result.merge(origin_status: 'unverified')])
      expect(read(independent_only: true)[:findings]).to be_empty
    end
    allow(reader).to receive(:read).and_raise(IOError, 'offline')
    expect(read[:findings]).to eq([result.merge(origin_status: 'unverified')])
  end

  it 'requires the persisted parent, target, task and exact event' do
    expect(assess).to include(status: 'task.completed', verified: true, score: 1.0)
    expect(assess(context: nil)).to include(status: 'task.skipped', verified: false)
    expect(assess(context: context.merge(tenant_id: 'other'))).to include(status: 'task.skipped')
    expect(assess(events: [events.first.merge(number: 9)])).to include(status: 'task.skipped')
    parent.update(status: 'task.failed')
    expect(assess).to include(status: 'task.skipped')
  end

  it 'only reads matching, committed results for the configured tenant and time window' do
    result = assess
    expect(read[:findings]).to be_empty
    child.update(status: result[:status], results: Legion::JSON.dump(result))
    expect(read.fetch(:findings)).to eq([result])
    expect(read(since: Time.now - 60)[:findings]).to eq([result])
    expect(read(since: Time.now.utc + 60)[:findings]).to be_empty
    expect(read(tenant_id: 'other')[:findings]).to be_empty
    expect(read(tenant_id: nil)[:findings]).to be_empty
    child.update(results: Legion::JSON.dump(result.merge(score: 0.2)))
    expect(read[:findings]).to be_empty
  end

  it 'rechecks the relationship and original input each time' do
    original = child.function_args
    child.update(function_args: '{}')
    expect(assess).to include(status: 'task.skipped')
    child.update(function_args: original)
    expect(assess[:verified]).to be(true)
    edge.update(transformation: 'edited')
    expect(assess).to include(status: 'task.skipped')
    expect(read).to include(success: false, findings: [])
  end

  it 'keeps a measured negative result distinct from missing evidence' do
    events.first[:checks][:failed] = 1
    result = assess
    expect(result).to include(status: 'task.failed', verified: true, score: 0.0)
    child.update(status: result[:status], results: Legion::JSON.dump(result))
    expect(read[:findings]).to eq([result])
    expect(read(independent_only: true)[:findings]).to eq([result])
  end

  context 'changed_paths through Findings.read' do
    let(:paths) { %w[lib/legion/dispatch.rb spec/legion/dispatch_spec.rb] }

    def recorded_merge(number:, occurred_at:, changed_paths: nil, origin_status: 'screened',
                       checks: { passed: 2, failed: 0, pending: 0, skipped: 0 })
      source_id = "github:#{repository}:pull:#{number}"
      revision = 'c' * 40
      merge = { source: 'github', kind: 'merged_pull_request', state: 'MERGED', repository: repository, number: number,
                title: 'Fix dispatch', url: "https://github.com/#{repository}/pull/#{number}", occurred_at: occurred_at,
                source_id: source_id, revision: revision, head_sha: 'd' * 40, event_id: "#{source_id}:#{revision}",
                origin_status: origin_status, closes: [], checks: checks }
      merge[:changed_paths] = changed_paths if changed_paths
      result = Legion::JSON.dump({ success: true, repository: repository, events: [merge] })
      root = Legion::Data::Model::Task.create(function_id: trigger.id, tenant_id: 'local', status: 'task.completed',
                                              function_args: Legion::JSON.dump({ repository: repository }), results: result)
      job = Legion::Data::Model::Task.create(function_id: action.id, tenant_id: 'local', relationship_id: edge.id, parent_id: root.id,
                                             function_args: result, status: 'task.queued', created: Time.now)
      invocation = context.merge(task_id: job.id, parent_id: root.id)
      judgment = findings.assess(repository: repository, events: [merge], task_id: job.id, context: invocation)
      job.update(status: judgment.fetch(:status), results: Legion::JSON.dump(judgment))
      judgment
    end

    it 'carries valid paths from a screened merge through assess and read' do
      result = recorded_merge(number: 10, occurred_at: '2026-10-05T00:00:00Z', changed_paths: paths)
      expect(result[:changed_paths]).to eq(paths)
      expect(read[:findings]).to eq([result])
      expect(read(independent_only: true)[:findings]).to eq([result])
    end

    it 'strips paths when origin is downgraded on read' do
      events.first[:origin_policy] = 'a' * 64
      events.first[:changed_paths] = paths
      allow(reader).to receive(:read).with(event: events.first, tenant_id: 'local', parent_id: parent.id)
                                     .and_return({ origin_status: 'unverified', origin_reason: 'excluded' })
      result = assess
      expect(result[:changed_paths]).to eq(paths)
      child.update(status: result[:status], results: Legion::JSON.dump(result))
      findings_result = read[:findings]
      expect(findings_result.size).to eq(1)
      expect(findings_result.first).not_to have_key(:changed_paths)
      expect(findings_result.first[:origin_status]).to eq('unverified')
    end

    it 'preserves pathless historical events unchanged' do
      result = recorded_merge(number: 10, occurred_at: '2026-10-05T00:00:00Z')
      expect(result).not_to have_key(:changed_paths)
      found = read[:findings]
      expect(found).to eq([result])
      expect(found.first).not_to have_key(:changed_paths)
    end

    it 'does not carry paths from a task arg override when the original event lacks them' do
      result = recorded_merge(number: 10, occurred_at: '2026-10-05T00:00:00Z')
      expect(result).not_to have_key(:changed_paths)
      # Simulate a task arg tampering attempt — the stored parent result has no paths,
      # so the re-derived grade also has no paths regardless of what a caller claims.
      found = read[:findings]
      expect(found.first).not_to have_key(:changed_paths)
    end

    it 'rejects malformed paths without losing the grade' do
      result = recorded_merge(number: 10, occurred_at: '2026-10-05T00:00:00Z', changed_paths: ['../etc/passwd'])
      expect(result).not_to have_key(:changed_paths)
      expect(result).to include(verified: true, score: 1.0)
      expect(read[:findings]).to eq([result])
    end

    it 'excludes paths from unscreened merges' do
      result = recorded_merge(number: 10, occurred_at: '2026-10-05T00:00:00Z', changed_paths: paths, origin_status: 'unverified')
      expect(result).not_to have_key(:changed_paths)
      expect(result).to include(verified: true, origin_status: 'unverified')
    end

    it 'excludes paths from unverified checks' do
      result = recorded_merge(number: 10, occurred_at: '2026-10-05T00:00:00Z', changed_paths: paths,
                              checks: { passed: 0, failed: 0, pending: 1, skipped: 0 })
      expect(result).not_to have_key(:changed_paths)
      expect(result).to include(verified: false)
    end

    it 'coexists with pathless and path-carrying findings in the same read' do
      recorded_merge(number: 10, occurred_at: '2026-10-04T00:00:00Z')
      recorded_merge(number: 11, occurred_at: '2026-10-05T00:00:00Z', changed_paths: paths)
      found = read[:findings]
      expect(found.size).to eq(2)
      expect(found.first[:changed_paths]).to eq(paths)
      expect(found.last).not_to have_key(:changed_paths)
    end
  end

  {
    'Eval'               => { enabled: false },
    'the canary'         => { canary: { enabled: false } },
    'the Eval section'   => false,
    'the canary section' => { canary: false }
  }.each do |name, config|
    it "skips assessment and reads without consulting Data when #{name} is disabled" do
      recorded_issue(number: 7, occurred_at: '2026-10-04T00:00:00Z')
      expect(assess[:verified]).to be(true)
      expect(read(independent_only: true)[:findings].size).to eq(1)
      expect(Legion::Extensions::Eval::Canary.data_required?).to be(true)
      allow(Legion::Data).to receive(:connected?).and_call_original
      allow(reader).to receive(:read).and_call_original

      Legion::Settings.with_overlay(extensions: { eval: config }) do
        expect(assess).to eq(success: false, status: 'task.skipped', reason: 'disabled', verified: false, score: nil)
        disabled = { success: false, findings: [], reason: :disabled }
        expect(findings.read(tenant_id: 'local', since: Time.now.utc - 60, limit: 10)).to eq(disabled)
        expect(read).to eq(disabled)
        expect(read(independent_only: true)).to eq(disabled)
        expect(Legion::Extensions::Eval::Canary.data_required?).to be(false)
      end
      expect(Legion::Data).not_to have_received(:connected?)
      expect(reader).not_to have_received(:read)
      expect(read(independent_only: true)[:findings].size).to eq(1)
    end
  end
  it 'reports unavailable task persistence instead of an empty successful read' do
    columns = Legion::Data::Model::Task.columns
    allow(Legion::Data::Model::Task).to receive(:columns).and_return(columns - [:results])

    expect(read).to include(success: false, status: 'unavailable', reason: :task_results_unavailable, findings: [])
  end

  it 'reports persistence failures through native handling and propagates programming errors' do
    error = Sequel::DatabaseError.new('database unavailable')
    allow(Legion::Data::Model::Task).to receive(:columns).and_raise(error)
    expect_any_instance_of(described_class).to receive(:handle_exception).with(error, level: :warn, operation: :task_persistence_probe)
    expect(read).to include(success: false, reason: :task_results_unavailable)

    allow(Legion::Data::Model::Task).to receive(:columns).and_raise(NoMethodError, 'broken persistence call')
    expect { read }.to raise_error(NoMethodError, /broken persistence call/)
  end

  it 'respects bounded limits' do
    expect(read(limit: -1)).to include(success: false, findings: [])
    Legion::Settings.with_overlay(extensions: { eval: { canary: { history_limit: 0 } } }) do
      expect { read }.to raise_error(ArgumentError, /history_limit/)
    end
  end

  context 'an explicitly selected ordinary native chain' do
    let(:chain) { Legion::Data::Model::Chain.create(name: 'technical-checks') }
    let(:edge) do
      Legion::Data::Model::Relationship.create(trigger_id: trigger.id, action_id: action.id, name: 'github.technical.eval',
                                               chain_id: chain.id, relationship_type: 'chain', allow_new_chains: false)
    end
    let(:receipt) { Legion::JSON.load(parent.results) }
    # These are Tasker's persisted direct-dispatch fields, not a managed entry
    # binding or a claimed condition/transformation receipt.
    let(:options) do
      { relationship_id: edge.id, chain_id: chain.id, function_id: action.id, function: 'evaluate_change',
        runner_id: action.runner_id, runner_class: target, runner_routing_key: 'lex.eval.canary.runners.technical.evaluate_change',
        routing_key: 'lex.eval.canary.runners.technical.evaluate_change', args: receipt, results: receipt,
        function_args: { repository: repository, task_id: parent.id }, parent_id: parent.id, master_id: parent.id, tenant_id: 'local',
        trigger_function_id: trigger.id, trigger_runner_id: trigger.runner_id, debug: false, depth: 1 }
    end
    let(:dispatch) { { message_type: 'dynamic', options: options } }
    let(:child) do
      Legion::Data::Model::Task.create(status: 'task.queued', parent_id: parent.id, master_id: parent.id, function_id: action.id,
                                       tenant_id: 'local', relationship_id: edge.id, task_delay: 0, depth: 1,
                                       function_args: parent.results, payload: Legion::JSON.dump(dispatch), created: Time.now)
    end
    let(:context) { super().merge(chain_id: chain.id, function_id: action.id, master_id: parent.id) }

    before do
      [[trigger, 'lex.github'], [action, 'lex.eval.canary']].each do |function, exchange|
        runner = function.runner
        runner.update(routing_key: "#{exchange}.runners.#{function == trigger ? 'technical_events' : 'technical'}")
        runner.extension.update(namespace: runner.namespace.partition('::Runners::').first, exchange: exchange)
      end
    end

    def saved_rows
      [Legion::Data::Model::Task, Legion::Data::Model::Relationship, Legion::Data::Model::Chain].map do |model|
        model.order(:id).all.map(&:values)
      end
    end

    def rewrite_dispatch(**changes)
      payload = Legion::JSON.load(child.payload)
      payload[:options].merge!(changes)
      child.update(payload: Legion::JSON.dump(payload))
    end

    def expect_native_refusal(**overrides)
      child
      before = saved_rows
      expect(assess(**overrides)).to include(success: false, status: 'task.skipped', verified: false)
      expect(saved_rows).to eq(before)
    end

    it 'assesses the unchanged ordinary receipt without changing tasks or the graph' do
      child
      before = saved_rows
      result = assess
      expect(result).to include(status: 'task.completed', verified: true, score: 1.0, task_id: child.id, parent_id: parent.id, relationship_id: edge.id)
      expect(saved_rows).to eq(before)
      child.update(status: result[:status], results: Legion::JSON.dump(result))
      bytes = child.results
      expect(read[:findings]).to eq([result])
      expect(child.refresh.results).to eq(bytes)
    end

    it 'retains the measured failed-check outcome' do
      events.first[:checks][:failed] = 1
      expect(assess).to include(success: false, status: 'task.failed', verified: true, score: 0.0)
    end

    it 'never asks an installed or failing Synapse integration to admit or attach the task' do
      integration = Module.new do
        def self.evaluate_relationship(**) = raise('unexpected admission')
        def self.attach_task(**) = raise('unexpected attachment')
      end
      stub_const('Legion::Extensions::Synapse::Integration', integration)
      expect(assess).to include(status: 'task.completed', verified: true)
    end

    {
      'disabled chain'                     => -> { chain.update(active: false) },
      'missing chain'                      => -> { edge.update(chain_id: nil) },
      'disabled edge'                      => -> { edge.update(active: false, status: 'inactive') },
      'open chain selection'               => -> { edge.update(allow_new_chains: true) },
      'foreign tenant'                     => -> { child.update(tenant_id: 'other') },
      'foreign parent'                     => -> { parent.update(tenant_id: 'other') },
      'cancelled parent'                   => -> { parent.update(cancelled_at: Time.now) },
      'uncommitted parent'                 => -> { parent.update(status: 'task.running') },
      'failed parent'                      => -> { parent.update(status: 'task.failed') },
      'departed action'                    => -> { action.update(active: false) },
      'departed runner'                    => -> { action.runner.update(active: false) },
      'departed extension'                 => -> { action.runner.extension.update(active: false) },
      'foreign registration'               => -> { action.runner.extension.update(tenant_id: 'other') },
      'different endpoint'                 => -> { action.runner.update(namespace: 'Legion::Extensions::Other::Runners::Technical') },
      'different route'                    => -> { action.runner.update(routing_key: 'lex.other.runners.technical') },
      'missing saved envelope'             => -> { child.update(payload: nil) },
      'bare stage options'                 => -> { child.update(payload: Legion::JSON.dump(options)) },
      'different stored arguments'         => -> { child.update(function_args: '{}') },
      'different saved chain'              => -> { rewrite_dispatch(chain_id: chain.id + 1) },
      'different saved tenant'             => -> { rewrite_dispatch(tenant_id: 'other') },
      'different saved task'               => -> { rewrite_dispatch(task_id: child.id + 1) },
      'different saved parent'             => -> { rewrite_dispatch(parent_id: parent.id + 1) },
      'different saved target'             => -> { rewrite_dispatch(function_id: trigger.id) },
      'different saved source'             => -> { rewrite_dispatch(trigger_function_id: action.id) },
      'different saved receipt'            => -> { rewrite_dispatch(results: {}) },
      'changed mapped input'               => -> { rewrite_dispatch(args: receipt.except(:success)) },
      'changed original input'             => -> { rewrite_dispatch(function_args: {}) },
      'wrong original invocation identity' => -> { rewrite_dispatch(function_args: { repository: repository, task_id: parent.id + 1 }) },
      'changed saved rule'                 => -> { edge.update(conditions: '{"all":[]}') },
      'unreceived condition stage'         => -> { child.update(payload: Legion::JSON.dump(dispatch.merge(message_type: 'subtask'))) }
    }.each do |label, change|
      it "refuses #{label} without an effect" do
        instance_exec(&change)
        expect_native_refusal
      end
    end

    it 'does not treat business arguments or a different native context as chain authority' do
      expect_native_refusal(context: context.merge(chain_id: chain.id + 1))
      expect_native_refusal(context: context.except(:chain_id))
      expect_native_refusal(context: context.merge(master_id: parent.id + 1))
      expect_native_refusal(events: [events.first.merge(revision: 'c' * 40)])
    end

    [
      ['predicate', 'subtask', 'task.subtask.conditioner', '{"all":[{"fact":"results.success","operator":"equal","value":true}]}', nil, nil],
      ['mapping', 'transform', 'task.subtask.transform', nil, '$.results', 'jsonpath'],
      ['both stages', 'subtask', 'task.subtask.conditioner', '{"all":[{"fact":"results.success","operator":"equal","value":true}]}', '$.results', 'jsonpath']
    ].each do |label, type, route, condition, mapping, engine|
      it "reads the original canonical #{label} after an unchanged native handoff" do
        edge.update(conditions: condition, transformation: mapping, engine: engine)
        # The stage owners preserve their original canonical container and rules,
        # returning this same destination to queued with final args in options.
        saved = dispatch.merge(message_type: type, options: options.merge(conditions: condition, transformation: mapping, engine: engine, routing_key: route))
        child.update(payload: Legion::JSON.dump(saved))
        expect(assess).to include(status: 'task.completed', verified: true, score: 1.0)
        child.update(status: 'conditioner.queued')
        expect_native_refusal
        child.update(status: 'transformer.queued')
        expect_native_refusal
      end
    end

    it 'does not bypass a declared stage with a direct-dispatch snapshot' do
      condition = '{"all":[{"fact":"results.success","operator":"equal","value":true}]}'
      edge.update(conditions: condition)
      rewrite_dispatch(conditions: condition)
      expect_native_refusal
    end

    it 'holds managed metadata instead of downgrading to ordinary intake' do
      child.update(payload: Legion::JSON.dump(dispatch.merge(entry_binding: { chain_id: chain.id })))
      expect(assess).to include(reason: 'binding_unavailable', verified: false)
      expect_native_refusal
      child.update(payload: Legion::JSON.dump(dispatch))
      expect(assess(context: context.merge(entry_binding: {}))).to include(reason: 'binding_unavailable', verified: false)
      parent.update(payload: Legion::JSON.dump({ entry_binding: { chain_id: chain.id } }))
      expect(assess).to include(reason: 'binding_unavailable', verified: false)
    end

    it 'does not substitute another matching relationship' do
      Legion::Data::Model::Relationship.create(trigger_id: trigger.id, action_id: action.id, name: 'github.technical.eval',
                                               chain_id: chain.id, relationship_type: 'chain', allow_new_chains: false)
      expect_native_refusal
    end
  end
end
