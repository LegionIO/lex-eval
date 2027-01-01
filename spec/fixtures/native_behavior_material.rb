# frozen_string_literal: true

# Invoked only by the full suite with genuine selected SDKs and a disposable DB.
require 'legion'
require 'legion/data'
require 'legion/extensions/developer'
require 'legion/extensions/eval'
require 'legion/extensions/eval/runners/behavior'

module NativeBehaviorMaterial
  extend self

  class Interrupted < StandardError; end

  def check(value:, **)
    raise 'native behavior material contract failed' unless value
  end

  def material(reference:, value:, role:, **)
    bytes = Legion::JSON.dump(value)
    @materials << { reference: reference, role: role, bytes: bytes }
    { reference: reference, digest: Digest::SHA256.hexdigest(bytes) }
  end

  def definition(scenario:, **)
    @materials = []
    original = { implementation: 'original proposal', revision: 'b' * 64 }
    corpus = scenario == 'false_independence' ? original : { corpus: 'original independent observations', revision: 'a' * 64 }
    evaluator = material(reference: 'corpus-source', role: 'source', value: corpus)
    proposer = material(reference: 'proposal-source', role: 'source', value: original)
    behavior = material(reference: 'behavior', role: 'behavior', value: { required: %w[location maintainer] })
    input = material(reference: 'public-input', role: 'public_input', value: { required: %w[location maintainer] })
    expected = material(reference: 'expected', role: 'expected', value: [%w[maintainer location]])
    controls = { parent: ['location'], competent: %w[location maintainer], wrong: %w[location maintainer extra] }.to_h do |name, output|
      value = { observations: [{ case_id: 'fields', public_input_ref: input, observation_ref: "#{name}-observation", output: output }] }
      [name, material(reference: name.to_s, role: 'control', value: value)]
    end
    policy = material(reference: 'rubric', role: 'policy', value: { required: ['missing-fields'] })
    verifier = material(reference: 'verifier', role: 'verifier', value: {
                          evaluator_ref: evaluator, proposer_ref: proposer,
                          cases: [{ case_id: 'fields', competent_ref: controls[:competent], wrong_ref: controls[:wrong], parent_ref: controls[:parent] }]
                        })
    value = {
      schema_version: 2, scope_ref: 'scope-1', behavior_ref: behavior, parent_ref: controls[:parent],
      obligations: [{ id: 'missing-fields', case_id: 'fields', required: true }], protected_check_ids: [],
      policy_ref: policy, policy_digest: policy[:digest], verifier_ref: verifier,
      limits: { max_cases: 128, input_bytes: 1_048_576, record_bytes: 4_194_304 },
      cases: [{ case_id: 'fields', behavior_ref: behavior, shared_parent: controls[:parent], public_input_refs: [input],
                expected_ref: expected, comparator: { type: 'exact_set' }, control_ref: controls[:competent],
                prior_positive_check_ids: [], reset_sha256: 'c' * 64 }]
    }
    value[:cases].first[:expected_ref] = expected.merge(digest: 'f' * 64) if scenario == 'tampered_control'
    material(reference: 'definition', role: 'definition', value: value)
  end

  def prepare(context:, scenario:, **)
    owner = Legion::Extensions::Developer::Helpers::ProjectRequest
    schema = Legion::Extensions::Developer::Helpers::ProjectSchema
    source = definition(scenario: scenario)
    operation = { action: 'freeze_checks', destination: { function_id: 17 }, input_ref: 'freeze-input', effect_receipt_ref: 'freeze-effect',
                  definition_ref: source[:reference], definition_digest: source[:digest], materials: @materials.map { |item| item[:reference] },
                  outputs: { assessment: { reference: 'frozen-definition', role: 'assessment', max_bytes: 65_536, expected_absence: true } } }
    if scenario == 'held_next'
      operation[:next_stage] = 'grade-1'
      operation[:outputs][:next_input] = { reference: 'grade-input', role: 'assignment', max_bytes: 65_536, expected_absence: true }
    end
    request = { schema: 1, project_ref: 'project-1', request_ref: 'request-1', request_revision: 1, scope_ref: 'scope-1', request_kind: 'consequence',
                materials: @materials.map do |item|
                  item.slice(:reference, :role).merge(byte_length: item[:bytes].bytesize, sha256: Digest::SHA256.hexdigest(item[:bytes]))
                end,
                operations: { 'freeze-1': operation, 'grade-1': { action: 'grade', destination: { function_id: 18 }, input_ref: 'grade-input',
                                                                effect_receipt_ref: 'grade-effect', outputs: {} } } }
    saved = owner.record_request(project_ref: 'project-1', request_ref: 'request-1', revision: 1, request: request, expected_revision: nil,
                                 task_context: context, initial_materials: @materials)
    check(value: saved[:success])
    row = Legion::Extensions::Developer::Data::Model::DeveloperRequest.reopen(invocation_ref: saved[:invocation_ref],
                                                                              invocation_digest: saved[:invocation_digest], task_context: context)
    assignment = operation.except(:input_ref, :materials).merge(schema: 1, project_ref: 'project-1', request_ref: 'request-1', request_revision: 1,
                                                                request_digest: saved[:request_digest], scope_ref: 'scope-1',
                                                                operation_id: 'freeze-1', output_scope: 'scope-1')
    bytes = schema.bytes(value: assignment)
    Legion::Extensions::Developer::Data::Model::DeveloperMaterial.commit(request: row, reference: 'freeze-input', role: 'assignment', bytes: bytes,
                                                                         task_context: context)
    { scope_ref: 'scope-1', operation_id: 'freeze-1', input_ref: 'freeze-input', input_digest: schema.digest(bytes: bytes) }
  end

  def instrumentation(owner:, scenario:, observed:, **)
    TracePoint.new(:call, :return) do |event|
      if event.event == :call && event.defined_class == Legion::Extensions::Eval::Helpers::BehaviorReceiver && event.method_id == :perform
        observed[:performed] += 1
      end
      next unless event.event == :return && event.self.equal?(owner) && !observed[:interrupted]

      value = event.return_value
      lost_ack = scenario == 'lost_ack' && event.method_id == :commit_material && value.is_a?(Hash) && value[:reference] == 'frozen-definition'
      lost_completion = scenario == 'lost_completion' && event.method_id == :commit_effect && value.is_a?(Hash) && value[:state] == :completed
      next unless lost_ack || lost_completion

      observed[:interrupted] = true
      raise NativeBehaviorMaterial::Interrupted
    end
  end

  def first_attempt(arguments:, scenario:, **)
    Legion::Extensions::Eval::Runners::Behavior.freeze_checks(**arguments)
    check(value: !%w[lost_ack lost_completion].include?(scenario))
  rescue NativeBehaviorMaterial::Interrupted
    check(value: %w[lost_ack lost_completion].include?(scenario))
  end

  def exercise(context:, scenario:, **)
    arguments = prepare(context: context, scenario: scenario)
    owner = Legion::Extensions::Developer::Helpers::ProjectRequest
    observed = { performed: 0, interrupted: false }
    trace = instrumentation(owner: owner, scenario: scenario, observed: observed)
    trace.enable
    first_attempt(arguments: arguments, scenario: scenario)
    trace.disable
    before = owner.effect(scope_ref: 'scope-1', operation_id: 'freeze-1', task_context: context)
    check(value: before[:state] == (scenario == 'lost_ack' ? :admitted : :completed))
    trace.enable
    recovered = Legion::Extensions::Eval::Runners::Behavior.freeze_checks(**arguments)
    replay = Legion::Extensions::Eval::Runners::Behavior.freeze_checks(**arguments)
    trace.disable
    assert_result(result: recovered, replay: replay, before: before, scenario: scenario)
    check(value: observed[:performed] == 1)
    assert_material(owner: owner, context: context, result: recovered, scenario: scenario)
  ensure
    trace&.disable
  end

  def expected_outcome(scenario:, **)
    %w[false_independence tampered_control].include?(scenario) ? 'unassessed' : 'sealed'
  end

  def assert_result(result:, replay:, before:, scenario:, **)
    check(value: result == replay && result[:outcome] == expected_outcome(scenario: scenario))
    if scenario == 'held_next'
      check(value: result[:success] == false && %i[next_binding_unavailable next_assignment_unavailable chain_binding_mismatch].include?(result[:reason]))
      check(value: !result.key?(:next))
    else
      check(value: result[:success] && result[:status] == 'task.completed')
    end
    check(value: result[:effect] == before[:receipt]) unless scenario == 'lost_ack'
  end

  def assert_material(owner:, context:, result:, scenario:, **)
    material = owner.read_material(scope_ref: 'scope-1', operation_id: 'freeze-1', reference: result[:evaluator_ref], digest: result[:evaluator_digest],
                                   role: 'assessment', task_context: context)
    check(value: material[:success] && Legion::JSON.load(material[:material])[:status] == expected_outcome(scenario: scenario))
    check(value: result[:effect].dig(:payload, :effect, :kind) == 'material')
    check(value: result[:effect][:payload][:observed_result].keys.sort == %i[byte_length digest reference success])
    check(value: Legion::Extensions::Developer::Data::Model::DeveloperEffect.one?)
    check(value: Legion::Extensions::Developer::Data::Model::DeveloperMaterial.count == @materials.size + 2)
  end

  def run(database_path:, scenario:, **)
    previous = Legion::Settings[:data]
    profile = { adapter: 'sqlite', connected: false, creds: { database: database_path }, max_connections: 2, dev_fallback: false,
                local: { enabled: false }, cache: { auto_enable: false, static_cache: false }, models: { loaded: false }, migrations: { ran: false } }
    Legion::Settings.loader.settings[:data] = Legion::Settings::DeepMerge.deep_merge(previous, profile)
    Legion::Data.setup_global
    Legion::Extensions::Developer.build_settings
    Legion::Extensions::Developer.build_data
    Legion::Data::Model::Tenant.create(tenant_id: 'tenant-a', name: 'Synthetic Eval custody')
    context = { tenant_id: 'tenant-a', task_id: 8, parent_id: 3, master_id: 3, function_id: 17 }
    Thread.current[:legion_context] = context
    Legion::Settings.with_overlay(extensions: { developer: { custody: { enabled: true } },
                                                eval:      { runners: { behavior: { enabled: true } }, comparison_root: "#{database_path}.records" } }) do
      exercise(context: context, scenario: scenario)
    end
    check(value: Legion::Extensions::Developer.instance_variable_get(:@actors).nil? && Legion::Settings[:transport][:connected] != true)
    puts 'native-eval-material-replay-passed'
  ensure
    Legion::Data.shutdown
    Legion::Settings.loader.settings[:data] = previous
    Thread.current[:legion_context] = nil
  end
end

NativeBehaviorMaterial.run(database_path: ARGV.fetch(0), scenario: ARGV.fetch(1))
