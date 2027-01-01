# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'digest/sha2'
require 'legion/extensions/eval/helpers/behavior_contract'
require 'legion/extensions/exec/settings'
require 'legion/extensions/exec/helpers/public_call'

RSpec.describe Legion::Extensions::Eval::Client, 'recorded observation panel', if: RUBY_PLATFORM.include?('darwin') do
  around do |example|
    Dir.mktmpdir('eval-panel-') do |directory|
      @directory = directory
      @root = File.join(directory, 'records')
      @materials = {}
      example.run
    end
  end

  before do
    @spawned = 0
    allow(Process).to receive(:spawn).and_wrap_original do |original, *args, **options|
      @spawned += 1
      original.call(*args, **options)
    end
  end

  def material(reference:, value:, **)
    bytes = Legion::JSON.dump(value)
    row = { reference: reference, digest: Digest::SHA256.hexdigest(bytes) }
    @materials[reference] = row.merge(success: true, material: bytes, scope_ref: 'panel-scope')
    row
  end

  def reader(**)
    @reader ||= lambda do |reference:, expectation:|
      row = @materials[reference[:reference]]
      row if row && row[:digest] == reference[:digest] && expectation.all? { |key, value| row[key] == value }
    end
  end

  def cases(ids: %w[set card pair], **)
    @inputs ||= {
      'set'  => [material(reference: 'input-set', value: { kind: 'set' })],
      'card' => [material(reference: 'input-card', value: { kind: 'card', value: 6 })],
      'pair' => [material(reference: 'input-pair-a', value: { kind: 'pair', value: 2 }),
                 material(reference: 'input-pair-b', value: { kind: 'pair', value: 3 })]
    }
    @expected ||= {
      'set'  => [%w[location maintainer]],
      'card' => [{ answer: 7 }],
      'pair' => [{ n: 5 }, { n: 7 }]
    }
    1.upto(20) do |number|
      id = format('confirm-%02d', number)
      @inputs[id] ||= [material(reference: "input-#{id}", value: { kind: 'card', value: number + 6 })]
      @expected[id] ||= [{ answer: number + 7 }]
    end
    comparators = {
      'set'  => { type: 'exact_set' },
      'card' => { type: 'exact_object' },
      'pair' => { type: 'invariant_pair', relation: { operator: 'numeric_affine', left: '/n', right: '/n', multiplier: 1, offset: 2 } }
    }
    ids.map do |id|
      { case_id: id, behavior_ref: @behavior, shared_parent: @parent, public_input_refs: @inputs.fetch(id),
        expected_ref: material(reference: "expected-#{id}", value: @expected.fetch(id)), comparator: comparators.fetch(id, comparators.fetch('card')),
        control_ref: @competent, prior_positive_check_ids: %w[set confirm-01].include?(id) ? ["#{id}-check"] : [],
        reset_sha256: Digest::SHA256.hexdigest("reset #{id}") }
    end
  end

  def control_observations(outputs:, label:, **)
    @inputs.flat_map do |case_id, inputs|
      inputs.zip(outputs.fetch(case_id)).each_with_index.map do |(input, output), index|
        { case_id: case_id, public_input_ref: input, execution_ref: "#{label}-#{case_id}-#{index}", output: output }
      end
    end
  end

  def freeze_definition(ids: %w[set card pair], **)
    initialize_controls unless @parent
    @cases = cases(ids: ids)
    key = ids.first
    policy = material(reference: "rubric-#{key}", value: { checks: @cases.map { |row| "#{row[:case_id]}-check" } })
    verifier = material(reference: "verifier-#{key}", value: { evaluator_ref: @evaluator, proposer_ref: @proposer,
                                                       cases: @cases.map do |row|
                                                         { case_id: row[:case_id], competent_ref: @competent,
                                                           wrong_ref: @wrong, parent_ref: @parent }
                                                       end })
    definition = { schema_version: 2, scope_ref: 'panel-scope', behavior_ref: @behavior, parent_ref: @parent,
                   obligations: @cases.map { |row| { id: "#{row[:case_id]}-check", case_id: row[:case_id], required: true } },
                   cases: @cases, protected_check_ids: ["#{ids.first == 'set' ? 'set' : 'confirm-01'}-check"], policy_ref: policy,
                   policy_digest: policy[:digest],
                   limits: { max_cases: 128, input_bytes: 1_048_576, record_bytes: 4_194_304 }, verifier_ref: verifier }
    contract = Legion::Extensions::Eval::Helpers::BehaviorContract.new(root: @root, reader: reader, limits: definition[:limits])
    sealed = contract.freeze_checks(definition: definition, verifier: verifier)
    expect(sealed).to include(status: 'sealed')
    sealed[:evaluator_ref]
  end

  def initialize_controls(**)
    @behavior = material(reference: 'behavior', value: { purpose: 'independent panel' })
    @evaluator = material(reference: 'evaluator-source', value: { source: 'independent controls' })
    @proposer = material(reference: 'proposer-source', value: { source: 'proposed implementation' })
    @parent = material(reference: 'parent-controls', value: { observations: [] })
    cases
    wrong_outputs = @expected.to_h do |id, _|
      output = case id
               when 'set' then [%w[location other]]
               when 'pair' then [{ n: 5 }, { n: 5 }]
               else [{ answer: 0 }]
               end
      [id, output]
    end
    parent_outputs = wrong_outputs.merge('set' => @expected.fetch('set'), 'confirm-01' => @expected.fetch('confirm-01'))
    parent = control_observations(outputs: parent_outputs, label: 'parent')
    @materials[@parent[:reference]][:material] = Legion::JSON.dump({ observations: parent })
    @parent[:digest] = Digest::SHA256.hexdigest(@materials[@parent[:reference]][:material])
    @materials[@parent[:reference]][:digest] = @parent[:digest]
    @competent = material(reference: 'competent-controls', value: { observations: control_observations(outputs: @expected, label: 'good') })
    @wrong = material(reference: 'wrong-controls', value: { observations: control_observations(outputs: wrong_outputs, label: 'wrong') })
  end

  def source(arm:, **)
    set = @scenario == :regression && arm == 'arm-v' ? '%w[location other]' : '%w[location maintainer]'
    card = case arm
           when 'arm-r' then '0'
           when 'arm-q' then 'value == 6 ? value + 1 : 0'
           else @scenario == :confirmation_regression ? 'value == 7 ? 0 : value + 1' : 'value + 1'
           end
    pair = arm == 'arm-v' && @scenario != :tie ? 'value * 2 + 1' : '5'
    <<~RUBY
      module PanelCandidate
        def self.call(kind:, value: nil)
          case kind
          when 'set' then #{set}
          when 'card' then { answer: #{card} }
          when 'pair' then { n: #{pair} }
          end
        end
      end
      # #{arm}
    RUBY
  end

  def implementation(arm:, **)
    bytes = source(arm: arm)
    manifest = { schema_version: 1, entries: [{ path: 'candidate.rb', role: 'source', mode: 0o644,
                                                byte_length: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes), bytes: bytes }],
                 source_set_digest: nil, entry: 'candidate.rb', receiver: 'PanelCandidate', method: 'call',
                 calling_convention: 'keyword', dependencies: [] }
    source_manifest = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: manifest)
    manifest[:source_set_digest] = source_manifest.source_set_digest
    limits = Legion::Settings[:extensions][:exec][:isolation]
    execution_limits = { timeout_seconds: limits[:timeout_seconds], output_bytes: limits[:output_bytes], stderr_bytes: 8192,
                         cpu_seconds: limits[:timeout_seconds], file_bytes: 1_048_576 }
    value = { scope_ref: 'panel-scope', parent_ref: @parent, source_set_digest: manifest[:source_set_digest], manifest: manifest,
              runtime: Legion::Extensions::Exec::Helpers::IsolatedRuby.runtime, limits: limits, execution_limits: execution_limits }
    [material(reference: "implementation-#{arm}", value: value), value]
  end

  def plan(minimum_lead: 1, ids: %w[set card pair], comparison_id: 'panel-one', order_shift: 0, **)
    evaluator_ref = freeze_definition(ids: ids)
    @implementations ||= %w[arm-q arm-r arm-v].to_h { |arm| [arm, implementation(arm: arm)] }
    commitments = @implementations.to_h do |arm, (reference, value)|
      [arm, { implementation_ref: reference, source_set_digest: value[:source_set_digest] }]
    end
    @reveal = { comparison_id: comparison_id, subject_arm_id: 'arm-v', comparator_arm_ids: %w[arm-q arm-r],
                implementation_digests: commitments.transform_values { |item| item[:implementation_ref][:digest] },
                source_set_digests: commitments.transform_values { |item| item[:source_set_digest] }, nonce: 'a' * 64 }
    arms = %w[arm-q arm-r arm-v]
    order = @cases.each_with_index.flat_map do |row, index|
      arms.rotate(index + order_shift).map { |arm| { arm_id: arm, case_id: row[:case_id] } }
    end
    { schema_version: 2, comparison_id: comparison_id, arms: %w[arm-q arm-r arm-v], cases: @cases,
      common_pins: { evaluator_ref: evaluator_ref, arm_commitments: commitments }, order: order,
      origin_commitment_sha256: Legion::Extensions::Eval::Helpers::ComparisonCodec.digest(value: @reveal), minimum_lead: minimum_lead }
  end

  def client(**)
    @client ||= described_class.new(comparison_root: @root, execution_reader: reader)
  end

  def observe(slot:, **)
    _, implementation_value = @implementations.fetch(slot[:arm_id])
    row = @cases.find { |item| item[:case_id] == slot[:case_id] }
    observations = row[:public_input_refs].each_with_index.map do |input, index|
      bytes = @materials.fetch(input[:reference])[:material]
      result = Legion::Extensions::Exec::Helpers::PublicCall.new.call_manifest(
        manifest: implementation_value[:manifest], runtime: implementation_value[:runtime], public_input: bytes,
        input_digest: input[:digest]
      )
      expect(result).to include(success: true, status: :observed)
      ref = material(reference: "observation-#{slot[:arm_id]}-#{slot[:case_id]}-#{index}", value: result)
      @materials[ref[:reference]].merge!(operation_id: "observe-#{slot[:arm_id]}-#{slot[:case_id]}-#{index}", input_digest: input[:digest])
      ref
    end
    @observation_refs ||= {}
    @observation_refs[slot] = observations
    before_assessment = @spawned
    result = client.evaluate_check_observations(plan_id: @sealed[:plan_id], **slot, observation_refs: observations)
    expect(@spawned).to eq(before_assessment)
    expect(result).to include(status: 'assessed')
    expect(result[:execution_refs].size).to eq(observations.size)
    result
  end

  it 'scores nine complete vectors from twelve native starts and applies the frozen margin' do
    @plan = plan(minimum_lead: 2)
    @sealed = client.freeze_check_comparison(plan: @plan)
    expect(@sealed).to include(status: 'sealed')
    vectors = @plan[:order].map { |slot| observe(slot: slot) }
    expect(vectors.size).to eq(9)
    expect(vectors.sum { |row| row[:execution_refs].size }).to eq(12)
    score = client.score_check_comparison(plan_id: @sealed[:plan_id])
    expect(score).to include(status: 'scored', scores: { 'arm-v' => 3, 'arm-q' => 2, 'arm-r' => 1 })
    expect(client.decide_check_comparison(plan_id: @sealed[:plan_id], reveal: @reveal)).to include(status: 'tie', reason: 'margin_missed')
  end

  it 'refuses a panel when its configured native reader is absent' do
    result = described_class.new(comparison_root: @root).freeze_check_comparison(plan: { schema_version: 2 })
    expect(result).to include(status: 'unassessed', reason: 'execution_reader_required')
  end

  it 'replays a sealed plan without rereading unavailable independent material' do
    frozen = plan
    first = client.freeze_check_comparison(plan: frozen)
    expect(first).to include(status: 'sealed')
    @materials.clear
    expect(client.freeze_check_comparison(plan: frozen)).to eq(first)
    changed = frozen.merge(minimum_lead: 2)
    expect(client.freeze_check_comparison(plan: changed)).to include(status: 'unassessed', reason: 'immutable_plan_conflict')
  end

  it 'reports a strict lead without treating the panel as authority to adopt' do
    @plan = plan
    @sealed = client.freeze_check_comparison(plan: @plan)
    @plan[:order].each { |slot| observe(slot: slot) }
    expect(client.score_check_comparison(plan_id: @sealed[:plan_id])).to include(status: 'scored')
    decision = client.decide_check_comparison(plan_id: @sealed[:plan_id], reveal: @reveal)
    expect(decision).to include(status: 'win')
    expect(decision.keys & %i[approved adopted activated]).to be_empty
  end

  it 'keeps equal scores tied and a protected prior loss decisive' do
    @scenario = :tie
    @plan = plan
    @sealed = client.freeze_check_comparison(plan: @plan)
    @plan[:order].each { |slot| observe(slot: slot) }
    expect(client.score_check_comparison(plan_id: @sealed[:plan_id])[:scores]).to include('arm-v' => 2, 'arm-q' => 2)
    expect(client.decide_check_comparison(plan_id: @sealed[:plan_id], reveal: @reveal)).to include(status: 'tie')
  end

  it 'does not score eight of the nine declared vectors' do
    @plan = plan
    @sealed = client.freeze_check_comparison(plan: @plan)
    @plan[:order].first(8).each { |slot| observe(slot: slot) }
    expect(client.score_check_comparison(plan_id: @sealed[:plan_id])).to include(status: 'unassessed', reason: 'missing_vectors')
  end

  it 'does not credit one native start twice when opaque arms resolve to the same implementation' do
    @plan = plan
    @implementations['arm-r'] = @implementations.fetch('arm-q')
    @plan[:common_pins][:arm_commitments]['arm-r'] = @plan[:common_pins][:arm_commitments].fetch('arm-q')
    @reveal[:implementation_digests]['arm-r'] = @reveal[:implementation_digests].fetch('arm-q')
    @reveal[:source_set_digests]['arm-r'] = @reveal[:source_set_digests].fetch('arm-q')
    @plan[:origin_commitment_sha256] = Legion::Extensions::Eval::Helpers::ComparisonCodec.digest(value: @reveal)
    @sealed = client.freeze_check_comparison(plan: @plan)
    first, second = @plan[:order].first(2)
    expect(observe(slot: first)).to include(status: 'assessed')
    reused = client.evaluate_check_observations(plan_id: @sealed[:plan_id], **second, observation_refs: @observation_refs.fetch(first))
    expect(reused).to include(status: 'unassessed', reason: 'reused_execution_reference')
    expect(reused[:observation_refs]).to eq(@observation_refs.fetch(first))
  end

  it 'vetoes a subject with a protected regression even when its other cases pass' do
    @scenario = :regression
    @plan = plan
    @sealed = client.freeze_check_comparison(plan: @plan)
    @plan[:order].each { |slot| observe(slot: slot) }
    expect(client.score_check_comparison(plan_id: @sealed[:plan_id])).to include(status: 'scored')
    expect(client.decide_check_comparison(plan_id: @sealed[:plan_id], reveal: @reveal)).to include(
      status: 'loss', reason: 'prior_positive_regression'
    )
  end

  it 'freezes a disjoint twenty-case confirmation with the same implementations and refuses a protected loss' do
    @scenario = :confirmation_regression
    trial = plan
    @sealed = client.freeze_check_comparison(plan: trial)
    trial[:order].each { |slot| observe(slot: slot) }
    expect(client.score_check_comparison(plan_id: @sealed[:plan_id])).to include(status: 'scored')

    @root = File.join(@directory, 'confirmation-records')
    @client = nil
    ids = 1.upto(20).map { |number| format('confirm-%02d', number) }
    confirmation = plan(ids: ids, comparison_id: 'panel-confirmation', minimum_lead: 2, order_shift: 1)
    expect(confirmation[:common_pins][:arm_commitments]).to eq(trial[:common_pins][:arm_commitments])
    expect(confirmation[:cases].map { |row| row[:case_id] } & trial[:cases].map { |row| row[:case_id] }).to be_empty
    expect(confirmation[:order].first(3).map { |slot| slot[:arm_id] }).not_to eq(trial[:order].first(3).map { |slot| slot[:arm_id] })
    @sealed = client.freeze_check_comparison(plan: confirmation)
    expect(@sealed).to include(status: 'sealed')
    starts_before = @spawned
    confirmation[:order].first(59).each { |slot| observe(slot: slot) }
    expect(client.score_check_comparison(plan_id: @sealed[:plan_id])).to include(status: 'unassessed', reason: 'missing_vectors')
    observe(slot: confirmation[:order].last)
    expect(@spawned - starts_before).to eq(60)
    score = client.score_check_comparison(plan_id: @sealed[:plan_id])
    expect(score).to include(status: 'scored', scores: { 'arm-v' => 19, 'arm-q' => 0, 'arm-r' => 0 })
    expect(client.decide_check_comparison(plan_id: @sealed[:plan_id], reveal: @reveal)).to include(
      status: 'loss', reason: 'prior_positive_regression'
    )
  end
end
