# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'digest/sha2'
require 'legion/extensions/eval/helpers/behavior_contract'

RSpec.describe Legion::Extensions::Eval::Helpers::BehaviorContract do
  around do |example|
    Dir.mktmpdir('eval-behavior-') do |directory|
      @root = File.join(directory, 'records')
      @materials = {}
      example.run
    end
  end

  def material(reference:, value:)
    bytes = Legion::JSON.dump(value)
    commitment = { reference: reference, digest: Digest::SHA256.hexdigest(bytes) }
    @materials[reference] = { success: true, reference: reference, digest: commitment[:digest], material: bytes, scope_ref: 'scope-one' }
    commitment
  end

  def reader
    records = @materials
    lambda do |reference:, expectation:|
      row = records[reference[:reference]]
      next unless row && row[:digest] == reference[:digest]
      next unless expectation.all? { |key, value| row[key] == value }

      row
    end
  end

  def contract
    described_class.new(root: @root, reader: reader, limits: { max_cases: 128, input_bytes: 1_048_576, record_bytes: 4_194_304 })
  end

  def frozen_inputs(external: false)
    evaluator = material(reference: 'independent-source', value: { revision: 'a' * 64 })
    proposer = material(reference: 'proposed-source', value: { revision: 'b' * 64 })
    behavior = material(reference: 'declared-behavior', value: { description: 'Return independently required fields' })
    input = material(reference: 'public-input', value: { required: %w[location maintainer] })
    expected = material(reference: 'expected-values', value: [%w[maintainer location]])
    controls = { 'parent' => ['location'], 'competent' => %w[location maintainer], 'wrong' => %w[location maintainer extra] }.to_h do |name, output|
      identity = external ? { observation_ref: "#{name}-observation" } : { execution_ref: "#{name}-start" }
      value = { observations: [{ case_id: 'new-fields', public_input_ref: input, output: output }.merge(identity)] }
      [name, material(reference: "#{name}-observations", value: value)]
    end
    parent = controls.fetch('parent')
    policy = material(reference: 'independent-rubric', value: { required: ['missing-fields'] })
    verifier = material(reference: 'verifier-record', value: {
                          evaluator_ref: evaluator, proposer_ref: proposer,
                          cases: [{ case_id: 'new-fields', competent_ref: controls.fetch('competent'), wrong_ref: controls.fetch('wrong'), parent_ref: parent }]
                        })
    definition = {
      schema_version: 2, scope_ref: 'scope-one', behavior_ref: behavior, parent_ref: parent,
      obligations: [{ id: 'missing-fields', case_id: 'new-fields', required: true }], protected_check_ids: [],
      policy_ref: policy, policy_digest: policy[:digest], verifier_ref: verifier,
      limits: { max_cases: 128, input_bytes: 1_048_576, record_bytes: 4_194_304 },
      cases: [{ case_id: 'new-fields', behavior_ref: behavior, shared_parent: parent, public_input_refs: [input],
                expected_ref: expected, comparator: { type: 'exact_set' }, control_ref: controls.fetch('competent'),
                prior_positive_check_ids: [], reset_sha256: 'c' * 64 }]
    }
    { definition: definition, verifier: verifier }
  end

  it 'requires real independent provenance before sealing, without a trusted boolean substitute' do
    missing = { schema_version: 2, scope_ref: 'scope-one', obligations: [], cases: [] }
    result = contract.freeze_checks(definition: missing, verifier: { independent: true })
    expect(result).to include(status: 'unassessed')
  end

  it 'seals the exact independent definition once and preserves it when reopened' do
    inputs = frozen_inputs
    sealed = contract.freeze_checks(**inputs)
    expect(sealed).to include(status: 'sealed')
    expect(contract.freeze_checks(**inputs)).to eq(sealed)
    expect(contract.read(reference: sealed[:evaluator_ref])[:payload][:definition]).to eq(inputs[:definition])
    changed = inputs[:definition].merge(scope_ref: 'different-scope')
    expect(contract.freeze_checks(definition: changed, verifier: inputs[:verifier])).to include(status: 'unassessed', reason: 'immutable_record_conflict')
  end

  it 'refuses changed control bytes while retaining the independent expected bytes' do
    inputs = frozen_inputs
    expected = inputs[:definition][:cases].first[:expected_ref]
    bytes = @materials.fetch(expected[:reference])[:material].dup
    verifier = Legion::JSON.load(@materials.fetch(inputs[:verifier][:reference])[:material])
    competent = verifier[:cases].first[:competent_ref]
    wrong = verifier[:cases].first[:wrong_ref]
    @materials[wrong[:reference]][:material] = @materials[competent[:reference]][:material]
    expect(contract.freeze_checks(**inputs)).to include(status: 'unassessed')
    expect(@materials.fetch(expected[:reference])[:material]).to eq(bytes)
  end

  it 'does not turn a renamed proposer into an independent verifier' do
    inputs = frozen_inputs
    provenance = Legion::JSON.load(@materials.fetch(inputs[:verifier][:reference])[:material])
    source = Legion::JSON.load(@materials.fetch(provenance[:proposer_ref][:reference])[:material])
    provenance[:evaluator_ref] = material(reference: 'another-label', value: source)
    verifier = material(reference: 'renamed-verifier', value: provenance)
    expect(contract.freeze_checks(definition: inputs[:definition].merge(verifier_ref: verifier), verifier: verifier)).to include(status: 'unassessed')
  end

  it 'does not accept a competent-looking wrong control with its own valid digest' do
    inputs = frozen_inputs
    row = @materials.fetch(inputs[:verifier][:reference])
    value = Legion::JSON.load(row[:material])
    case_row = value[:cases].first
    good = @materials.fetch(case_row[:competent_ref][:reference])
    case_row[:wrong_ref] = material(reference: 'plausible-wrong', value: Legion::JSON.load(good[:material]))
    verifier = material(reference: 'replacement-verifier', value: value)
    expect(contract.freeze_checks(definition: inputs[:definition].merge(verifier_ref: verifier), verifier: verifier)).to include(status: 'unassessed')
  end

  it 'keeps known proposer-authored expectations unassessed despite valid material digests' do
    inputs = frozen_inputs
    provenance = Legion::JSON.load(@materials.fetch(inputs[:verifier][:reference])[:material])
    producer = { operation_id: 'proposer-operation', input_digest: 'e' * 64 }
    @materials.fetch(provenance[:proposer_ref][:reference]).merge!(producer)
    expected = inputs[:definition][:cases].first[:expected_ref]
    @materials.fetch(expected[:reference]).merge!(producer)
    expect(contract.freeze_checks(**inputs)).to include(status: 'unassessed', reason: 'independent_provenance_unavailable')
  end

  it 'does not turn another catalog label on the same native task into an independent source' do
    inputs = frozen_inputs(external: true)
    provenance = Legion::JSON.load(@materials.fetch(inputs[:verifier][:reference])[:material])
    origin = { native_task_ref: 17, function_id: 42, input_ref: 'public-input', input_digest: 'a' * 64 }
    @materials.fetch(provenance[:evaluator_ref][:reference]).merge!(origin.merge(source_operation: 'independent-label'))
    @materials.fetch(provenance[:proposer_ref][:reference]).merge!(origin.merge(source_operation: 'another-label'))

    expect(contract.freeze_checks(**inputs)).to include(status: 'unassessed', reason: 'independent_provenance_unavailable')
  end

  native_substitutions = { source_operation: 'changed-owner', input_ref: 'changed-input', input_digest: 'b' * 64 }.freeze
  %i[reader material native].each do |output_binding|
    it "grades a consumed external prediction from #{output_binding}, preserves replay and never fabricates an Exec start" do
      inputs = frozen_inputs(external: true)
      sealed = contract.freeze_checks(**inputs)
      expect(sealed[:status]).to eq('sealed')
      implementation = material(reference: 'implementation', value: { scope_ref: 'scope-one', parent_ref: inputs[:definition][:parent_ref],
                                                                     source_operation: 'outside-owner.actual-use', implementation_digest: 'd' * 64 })
      public_input = inputs[:definition][:cases].first[:public_input_refs].first
      output = %w[location maintainer]
      output_bytes = Legion::JSON.dump(output)
      bindings = { source_operation: 'outside-owner.actual-use', implementation_digest: 'd' * 64,
                   input_digest: public_input[:digest], output_digest: Digest::SHA256.hexdigest(output_bytes) }
      consumption = material(reference: 'consumption', value: bindings)
      receipt = bindings.merge(kind: 'external_prediction', implementation_ref: implementation,
                               observed_at: '2027-01-01T00:00:00Z', consumption_ref: consumption[:reference], consumption_digest: consumption[:digest])
      receipt[:output_ref] = material(reference: 'prediction-output', value: output)[:reference] unless output_binding == :reader
      receipt[:native_task_ref] = 17 if output_binding == :native
      observation = material(reference: 'prediction', value: receipt)
      origin = if output_binding == :native
                 { native_task_ref: 17, function_id: 42, input_ref: public_input[:reference], input_digest: public_input[:digest],
                   source_operation: 'outside-owner.actual-use' }
               else
                 { operation_id: 'original-source-operation', input_digest: 'e' * 64 }
               end
      @materials[observation[:reference]].merge!(origin)
      @materials[observation[:reference]].merge!(output: output, output_bytes: output_bytes) if output_binding == :reader
      grader = described_class.new(root: @root, reader: reader, limits: inputs[:definition][:limits], operation_id: 'grade-one', input_digest: 'f' * 64)
      result = grader.grade(evaluator_ref: sealed[:evaluator_ref], implementation_ref: implementation, observation_refs: [observation])
      expect(result).to include(verdict: 'pass', assessment_status: 'assessed', evidence_kind: 'external_prediction', execution_refs: [])
      expect(result[:observation_refs]).to eq([observation])
      expect(grader.grade(evaluator_ref: sealed[:evaluator_ref], implementation_ref: implementation, observation_refs: [observation])).to eq(result)
      changed = material(reference: 'different-prediction', value: {})
      expect(grader.grade(evaluator_ref: sealed[:evaluator_ref], implementation_ref: implementation, observation_refs: [changed])).to include(
        status: 'unassessed', reason: 'first_attempt_conflict'
      )
      if output_binding == :native
        native_substitutions.each do |field, changed|
          @materials.fetch(observation[:reference])[field] = changed
          fresh = described_class.new(root: @root, reader: reader, limits: inputs[:definition][:limits],
                                      operation_id: "changed-#{field}", input_digest: 'a' * 64)
          expect(fresh.grade(evaluator_ref: sealed[:evaluator_ref], implementation_ref: implementation, observation_refs: [observation])).to include(
            verdict: 'unassessed', reason: 'prediction_binding_mismatch'
          )
          @materials.fetch(observation[:reference])[field] = origin[field]
        end
      end
      next if output_binding == :reader

      @materials.fetch('prediction-output')[:material] = Legion::JSON.dump(['location'])
      fresh = described_class.new(root: @root, reader: reader, limits: inputs[:definition][:limits], operation_id: 'changed-output', input_digest: 'a' * 64)
      expect(fresh.grade(evaluator_ref: sealed[:evaluator_ref], implementation_ref: implementation, observation_refs: [observation])).to include(
        verdict: 'unassessed', reason: 'evidence_digest_mismatch'
      )
    end
  end
end
