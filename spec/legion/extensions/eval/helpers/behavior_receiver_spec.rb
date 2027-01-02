# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/helpers/behavior_receiver'

RSpec.describe Legion::Extensions::Eval::Helpers::BehaviorReceiver do
  let(:commits) { [] }
  let(:owner) do
    instance = Object.new
    instance.instance_variable_set(:@commits, commits)
    instance.define_singleton_method(:commit_material) do |**arguments|
      instance_variable_get(:@commits) << arguments
      { success: true, reference: 'next-input', digest: 'n' * 64, byte_length: arguments[:bytes].bytesize }
    end
    instance
  end
  let(:schema) do
    Module.new do
      def self.bytes(value:, **)
        Legion::JSON.dump(value)
      end
    end
  end
  let(:receiver) do
    described_class.new.tap do |instance|
      instance.instance_variable_set(:@owner, owner)
      instance.instance_variable_set(:@schema, schema)
      instance.instance_variable_set(:@scope_ref, 'scope-1')
      instance.instance_variable_set(:@operation_id, 'grade-1')
      instance.instance_variable_set(:@context, { task_id: 17 })
      instance.instance_variable_set(:@assignment, assignment)
    end
  end
  let(:assignment) do
    {
      action:                    'grade',
      project_ref:               'project-1',
      request_ref:               'request-1',
      request_revision:          3,
      request_digest:            'r' * 64,
      construction_policy:       'independently_assessed',
      candidate_ref:             'candidate-1',
      candidate_digest:          'c' * 64,
      terminal_selection:        'declared_terminal',
      terminal_selection_ref:    'selection-1',
      terminal_selection_digest: 's' * 64
    }
  end
  let(:operation) do
    {
      action:             'downstream',
      destination:        { function_id: 42 },
      input_ref:          'next-input',
      materials:          ['candidate-1'],
      effect_receipt_ref: 'downstream-effect',
      outputs:            {}
    }
  end
  let(:slot) { { role: 'assignment', expected_absence: true } }
  let(:receipt) { { reference: 'eval-effect', digest: 'e' * 64 } }
  let(:assessment) { { reference: 'assessment-1', digest: 'a' * 64 } }

  it 'binds external observation metadata to the actual completed producer task' do
    value = { reference: 'prediction-1', digest: 'p' * 64 }
    payload = { observed_result: value, input: { digest: 'i' * 64 }, effect: { task_id: 29 }, destination: { function_id: 42 } }
    owner.define_singleton_method(:effect) { |**| { success: true, state: :completed, receipt: { payload: payload } } }
    allow(receiver).to receive(:freeze_function?).with(function_id: 42).and_return(false)

    expect(receiver.authored_material(value: value, producer: ['prediction-operation', {}])).to include(
      operation_id: 'prediction-operation', input_digest: 'i' * 64, native_task_ref: 29
    )
    expect(receiver.authored_material(value: value.merge(digest: 'different'), producer: ['prediction-operation', {}])).to be_nil
  end

  it 'authenticates sibling output and consumption only through the original completed prediction receipt' do
    output = { reference: 'output-1', digest: Digest::SHA256.hexdigest('[]') }
    consumption = { reference: 'consumption-1', digest: Digest::SHA256.hexdigest('{}') }
    bytes = Legion::JSON.dump({ kind: 'external_prediction', output_ref: output[:reference], output_digest: output[:digest],
                               consumption_ref: consumption[:reference], consumption_digest: consumption[:digest] })
    observed = { reference: 'prediction-1', digest: Digest::SHA256.hexdigest(bytes) }
    payload = { observed_result: observed, input: { digest: 'i' * 64 }, effect: { task_id: 29 }, destination: { function_id: 42 } }
    receiver.instance_variable_set(:@request, { materials: [{ reference: 'prediction-1', role: 'observation' }], operations: {} })
    owner.define_singleton_method(:effect) { |**| { success: true, state: :completed, receipt: { payload: payload } } }
    owner.define_singleton_method(:read_material) { |**| { success: true, material: bytes } }
    allow(receiver).to receive(:freeze_function?).with(function_id: 42).and_return(false)

    expect(receiver.authored_material(value: output, producer: ['prediction-operation', {}])).to include(native_task_ref: 29)
    expect(receiver.authored_material(value: consumption, producer: ['prediction-operation', {}])).to include(native_task_ref: 29)
    expect(receiver.authored_material(value: output.merge(digest: 'different'), producer: ['prediction-operation', {}])).to be_nil
    bytes.replace('{}')
    expect(receiver.authored_material(value: output, producer: ['prediction-operation', {}])).to be_nil
  end

  describe '#custody_owner' do
    let(:local_context) { { tenant_id: nil, operation_owner: :process } }

    before do
      dependency = Gem.loaded_specs['lex-developer']
      skip 'selected Developer local custody is unavailable' unless dependency && dependency.version >= Gem::Version.new('0.1.12')

      require 'legion/extensions/developer/helpers/project_request'
      require 'legion/extensions/developer/helpers/local_project_request'
      receiver.instance_variable_set(:@context, local_context)
    end

    it 'selects the Developer local custody owner for a supported local context' do
      receiver.instance_variable_set(:@dependency_version, Gem::Version.new('0.1.12'))
      allow(Legion::Extensions::Developer::Helpers::LocalProjectRequest).to receive(:local_candidate?)
        .with(task_context: local_context).and_return(true)

      expect(receiver.send(:custody_owner)).to equal(Legion::Extensions::Developer::Helpers::LocalProjectRequest)
    end

    it 'retains the fleet custody owner before local custody support' do
      receiver.instance_variable_set(:@dependency_version, Gem::Version.new('0.1.11'))

      expect(receiver.send(:custody_owner)).to equal(Legion::Extensions::Developer::Helpers::ProjectRequest)
    end
  end

  it 'carries the immutable generic selection and adds the committed grade evidence' do
    result = receiver.send(:commit_next, receipt: receipt, assessment: assessment, selected: 'downstream-1', operation: operation, slot: slot)

    expect(result).to include(success: true, next: { scope_ref: 'scope-1', operation_id: 'downstream-1', input_ref: 'next-input', input_digest: 'n' * 64 })
    value = Legion::JSON.load(commits.fetch(0).fetch(:bytes))
    expect(value).to include(
      construction_policy:       'independently_assessed',
      candidate_ref:             'candidate-1',
      candidate_digest:          'c' * 64,
      terminal_selection:        'declared_terminal',
      terminal_selection_ref:    'selection-1',
      terminal_selection_digest: 's' * 64,
      assessment_ref:            'assessment-1',
      assessment_digest:         'a' * 64,
      predecessor_effect_ref:    'eval-effect',
      predecessor_effect_digest: 'e' * 64
    )
    expect(value).not_to include(:input_ref, :materials)
  end

  it 'carries the actual frozen evaluator instead of a supplied identity or grade commitment' do
    receiver.instance_variable_set(:@assignment, assignment.merge(action: 'freeze_checks', evaluator_ref: 'stale', evaluator_digest: 'z' * 64))

    receiver.send(:commit_next, receipt: receipt, assessment: assessment, selected: 'downstream-1', operation: operation, slot: slot)

    value = Legion::JSON.load(commits.fetch(0).fetch(:bytes))
    expect(value).to include(terminal_selection: 'declared_terminal', evaluator_ref: 'assessment-1', evaluator_digest: 'a' * 64)
    expect(value).not_to include(:assessment_ref, :assessment_digest)
  end

  { 'freeze_checks' => { status: 'sealed' }, 'grade' => { assessment_status: 'assessed', verdict: 'fail' } }.each do |action, artifact|
    it "projects immutable selection fields for installed predicates after reading the committed #{action}, including replay" do
      receiver.instance_variable_set(:@assignment, assignment.merge(action: action))
      payload = { effect: { task_id: 17, root_task_id: 17 }, observed_result: assessment }
      state = { receipt: receipt.merge(payload: payload) }
      allow(receiver).to receive(:read_assessment).with(material: assessment).and_return(success: true, material: Legion::JSON.dump(artifact))

      result = receiver.complete_return(state: state)

      expect(result).to include(assignment.slice(*described_class::NEXT_ASSIGNMENT_COMMITMENTS))
      expect(result).to include(success: true, status: 'task.completed', outcome: artifact[:verdict] || artifact[:status])
      expect(result).not_to have_key(:next)
      expect(receiver.complete_return(state: state)).to eq(result)
    end
  end
end
