# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/helpers/implementation_evidence'
require 'legion/extensions/eval/helpers/behavior_receiver'
require 'legion/extensions/exec/helpers/source_manifest'
require_relative '../../../../support/task_store'

RSpec.describe Legion::Extensions::Eval::Helpers::ImplementationEvidence do
  include_context 'with the native technical task store'

  subject(:evidence) { described_class.new(assignment: assignment, request: request, task_context: { tenant_id: 'local' }, input_bytes: 1_048_576) }

  let(:assignment) do
    { project_ref: 'project-1', request_ref: 'request-1', request_revision: 1, request_digest: Digest::SHA256.hexdigest('request'), scope_ref: 'scope-1' }
  end
  let(:function) do
    extension = Legion::Data::Model::Extension.create(name: 'developer_build')
    runner = Legion::Data::Model::Runner.create(extension_id: extension.id, namespace: 'Legion::Extensions::Developer::Build::Runners::Construction')
    Legion::Data::Model::Function.create(runner_id: runner.id, name: 'construct')
  end
  let(:parent) { { reference: 'parent-control', digest: Digest::SHA256.hexdigest('original parent observations') } }
  let(:producer) do
    ['construct-1', { action: 'construct', destination: { function_id: function.id }, input_ref: 'construct-input', parent_ref: parent,
                      outputs: { candidate:      { reference: 'candidate-1', role: 'candidate' },
                                 implementation: { reference: 'implementation-1', role: 'implementation' } } }]
  end
  let(:input_digest) { Digest::SHA256.hexdigest('original Construction assignment') }
  let(:arguments) { { scope_ref: 'scope-1', operation_id: 'construct-1', input_ref: 'construct-input', input_digest: input_digest } }
  let(:task) do
    Legion::Data::Model::Task.create(function_id: function.id, tenant_id: 'local', status: 'task.completed', function_args: Legion::JSON.dump(arguments))
  end
  let(:sources) { { 'example.rb' => "module Example\n  def self.call(value:) = value\nend\n" } }
  let(:request) do
    assignment.slice(:project_ref, :request_ref, :request_revision).merge(
      source_manifest: { schema: 1, revision: 1, source_set_digest: Digest::SHA256.hexdigest('original source manifest'),
                         entries: [{ path: 'example.rb', role: 'source', mode: '100644', material_ref: 'original-source',
                                     byte_length: sources['example.rb'].bytesize, sha256: Digest::SHA256.hexdigest(sources['example.rb']) }] }
    )
  end
  let(:implementation) do
    entries = sources.map { |path, bytes| { path: path, role: 'source', mode: 0o644, byte_length: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes), bytes: bytes } }
    manifest = { schema_version: 1, entries: entries, entry: 'example.rb', receiver: 'Example', method: 'call', calling_convention: 'keyword',
dependencies: [] }
    source = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: manifest)
    manifest[:source_set_digest] = source.source_set_digest
    { schema_version: 1, scope_ref: 'scope-1', parent_ref: parent, source_set_digest: source.source_set_digest, manifest: manifest,
      original_request: assignment.slice(:project_ref, :request_ref, :request_revision, :request_digest), parent_source_manifest: request[:source_manifest] }
  end
  let(:material) { record(reference: 'implementation-1', value: implementation) }
  let(:candidate) do
    assignment.merge(schema: 1, claim: 'project_candidate', operation_id: 'construct-1', source_set_digest: request[:source_manifest][:source_set_digest],
                     sources: sources, implementation_ref: material[:reference], implementation_digest: material[:digest],
                     implementation_source_set_digest: implementation[:source_set_digest])
  end
  let(:candidate_material) { record(reference: 'candidate-1', value: candidate) }
  let(:effect) do
    { schema: 1, action: 'construct', destination: { function_id: function.id }, request: assignment.except(:scope_ref).merge(tenant_id: 'local'),
      input: { reference: 'construct-input', digest: input_digest },
      effect: { kind: 'material', identity: 'candidate-1', task_id: task.id, root_task_id: task.id },
      observed_result: candidate_material.slice(:success, :reference, :digest, :byte_length) }
  end

  def record(reference:, value:)
    bytes = Legion::JSON.dump(value)
    { success: true, reference: reference, digest: Digest::SHA256.hexdigest(bytes), material: bytes, byte_length: bytes.bytesize }
  end

  def valid?(body: candidate, source: material, proof: effect, origin: producer)
    saved = record(reference: 'candidate-1', value: body)
    proof = proof.merge(observed_result: saved.slice(:success, :reference, :digest, :byte_length))
    evidence.valid?(candidate_material: saved, material: source, producer: origin, effect: proof)
  end

  it 'accepts the Construction producer shape only with its real completed Task and exact original commitments' do
    expect(valid?).to be(true)
    expect(task[:function_args]).to eq(Legion::JSON.dump(arguments))
  end

  it 'rejects resealed candidate substitutions rather than trusting its claim label' do
    { operation_id: 'other-operation', scope_ref: 'other-scope', request_digest: 'f' * 64, implementation_ref: 'other-material',
      implementation_digest: 'f' * 64, source_set_digest: 'f' * 64, implementation_source_set_digest: 'f' * 64,
      sources: { 'example.rb' => 'different source bytes' } }.each do |key, changed|
      expect(valid?(body: candidate.merge(key => changed))).to be(false), key.to_s
    end
  end

  it 'rejects an implementation that differs from the bound parent, request or complete candidate sources' do
    { scope_ref: 'other-scope', parent_ref: nil, original_request: {}, parent_source_manifest: {},
      source_set_digest: 'f' * 64, manifest: { entries: [] } }.each do |key, changed|
      changed_value = implementation.merge(key => changed)
      changed_material = record(reference: 'implementation-1', value: changed_value)
      changed_candidate = candidate.merge(implementation_digest: changed_material[:digest])
      expect(valid?(body: changed_candidate, source: changed_material)).to be(false), key.to_s
    end
  end

  it 'requires the declared material roles and the original native effect identity' do
    { action: 'grade', destination: { function_id: function.id + 1 }, request: {},
      input: { reference: 'changed-input', digest: input_digest },
      effect: { kind: 'material', identity: 'unrelated', task_id: task.id, root_task_id: task.id } }.each do |key, changed|
      expect(valid?(proof: effect.merge(key => changed))).to be(false), key.to_s
    end
    wrong = producer.last.merge(outputs: { implementation: { reference: 'implementation-1', role: 'candidate' } })
    expect(valid?(origin: ['construct-1', wrong])).to be(false)
  end

  it 'does not accept missing or changed native Task evidence or another registered function' do
    { status: 'task.queued', tenant_id: 'other-tenant', function_args: Legion::JSON.dump(arguments.merge(input_digest: 'f' * 64)) }.each do |key, changed|
      original = task[key]
      task.update(key => changed)
      expect(valid?).to be(false), key.to_s
      task.update(key => original)
    end
    expect(valid?(proof: effect.merge(effect: effect[:effect].merge(task_id: task.id + 1000)))).to be(false)
    function.runner.update(namespace: 'Legion::Extensions::Eval::Runners::Behavior')
    expect(valid?).to be(false)
  end

  it 'refuses absent or changed exact bytes even with an otherwise plausible candidate receipt' do
    expect(evidence.valid?(candidate_material: candidate_material, material: material.merge(material: '{}'), producer: producer, effect: effect)).to be(false)
    expect(evidence.valid?(candidate_material: candidate_material.merge(material: '{}'), material: material, producer: producer, effect: effect)).to be(false)
    expect(evidence.valid?(candidate_material: candidate_material, material: material.merge(success: false), producer: producer, effect: effect)).to be(false)
  end

  context 'with the qualified Developer implementation producer' do
    let(:revised_source) { sources.fetch('example.rb').sub('= value', '= value + 1') }
    let(:grade_function) do
      extension = Legion::Data::Model::Extension.create(name: 'eval')
      runner = Legion::Data::Model::Runner.create(extension_id: extension.id, namespace: 'Legion::Extensions::Eval::Runners::Behavior')
      Legion::Data::Model::Function.create(runner_id: runner.id, name: 'grade')
    end

    before do
      dependency = Gem.loaded_specs['lex-developer']
      selected = File.directory?(File.expand_path('../../../../../.ci-dependencies/lex-developer', __dir__))
      available = dependency && dependency.version >= Gem::Version.new('0.1.18')
      expect(available).to be_truthy if selected
      skip 'selected native implementation producer is unavailable' unless available

      require 'legion'
      require 'legion/llm'
      require 'legion/extensions/exec'
      require 'legion/extensions/developer'
      require 'legion/extensions/developer/build/runners/construction'
    end

    def native_request
      original = sources.fetch('example.rb')
      construct = producer.last.merge(
        effect_receipt_ref: 'construct-effect', materials: ['original-source'],
        exec_manifest: { schema_version: 1, entries: [{ path: 'example.rb', role: 'source', mode: 0o644 }],
                         entry: 'example.rb', receiver: 'Example', method: 'call', calling_convention: 'keyword', dependencies: [] },
        context: { schema: 1, required: true, max_bytes: 4096,
                   items: [{ label: 'example.rb', reference: 'original-source', role: 'source',
                             digest: Digest::SHA256.hexdigest(original), byte_length: original.bytesize }] },
        outputs: { candidate:      { reference: 'candidate-1', role: 'candidate', max_bytes: 65_536, expected_absence: true },
                   implementation: { reference: 'implementation-1', role: 'implementation', max_bytes: 65_536, expected_absence: true } }
      )
      request.merge(schema: 1, scope_ref: 'scope-1', request_kind: 'construct', construction_policy: 'artifact_only',
                    materials: [{ reference: 'original-source', role: 'source', byte_length: original.bytesize, sha256: Digest::SHA256.hexdigest(original) }],
                    permitted_edits: [{ action: 'replace', path: 'example.rb', prior_digest: Digest::SHA256.hexdigest(original) }],
                    initial_assignment: { operation_id: 'construct-1', max_bytes: 32_768 },
                    operations: { 'construct-1': construct, 'grade-1': { action: 'grade', destination: { function_id: grade_function.id },
                                                                      input_ref: 'grade-input', effect_receipt_ref: 'grade-effect',
                                                                      materials: %w[candidate-1 implementation-1], outputs: {} } })
    end

    def with_context(context)
      previous = Thread.current[:legion_context]
      Thread.current[:legion_context] = context
      yield
    ensure
      Thread.current[:legion_context] = previous
    end

    it 'reads actual public Construction output through original named custody and its completed producer Task' do
      Dir.mktmpdir('eval-native-implementation-') do |directory|
        Legion::Settings.with_overlay(extensions: { developer: { custody: { enabled: false, local_enabled: true,
                                                                           max_material_bytes: 1_048_576, max_manifest_entries: 1024 },
                                                                 build:   { enabled: true, service_enabled: true } },
                                                    exec:      Legion::Extensions::Exec.default_settings }) do
          Legion::Data::Local.setup(database: File.join(directory, 'custody.sqlite3'))
          exercise_native_construction
        ensure
          Legion::Data::Local.shutdown
        end
      end
    end

    def exercise_native_construction
      task.update(tenant_id: nil, status: 'task.running')
      context = { task_id: task.id, function_id: function.id, principal_id: 'process-owner', principal_type: :human,
                  principal_source: :process, operation_owner: :process }
      owner = Legion::Extensions::Developer::Helpers::LocalProjectRequest
      original = native_request
      saved, arguments = record_native_request(owner: owner, original: original, context: context)
      result = construct_native_candidate(arguments: arguments, context: context)
      reader = native_material_reader(owner: owner, original: original, saved: saved, context: context)
      reference = { reference: result[:implementation_ref], digest: result[:implementation_digest] }
      read = reader.read_reference(reference: reference, expectation: { scope_ref: 'scope-1' })
      expect(read).to include(success: true, native_task_ref: task.id, operation_id: 'construct-1')
      expect(Legion::JSON.load(read[:material])[:manifest][:entries].first[:bytes]).to eq(revised_source)
      expect(reader.read_reference(reference: reference.merge(digest: 'f' * 64), expectation: {})).to be_nil
      expect(Legion::LLM).to have_received(:chat).once
      expect(Legion::Data::Model::Local::Developer::Effect.on.count).to eq(1)
    end

    def record_native_request(owner:, original:, context:)
      saved = with_context(context) do
        owner.record_request(project_ref: 'project-1', request_ref: 'request-1', revision: 1, request: original, expected_revision: nil,
                             initial_materials: [{ reference: 'original-source', role: 'source', bytes: sources.fetch('example.rb') }], task_context: context)
      end
      expect(saved[:success]).to be(true), saved[:reason].to_s
      assigned = with_context(context) { owner.commit_initial_assignment(project_ref: 'project-1', request_ref: 'request-1', task_context: context) }
      expect(assigned[:success]).to be(true), assigned[:reason].to_s
      arguments = assigned.slice(:scope_ref, :operation_id, :input_ref, :input_digest)
      task.update(function_args: Legion::JSON.dump(arguments))
      [saved, arguments]
    end

    def construct_native_candidate(arguments:, context:)
      content = Legion::JSON.dump({ format: 'whole_file', edits: [{ path: 'example.rb', before: sources.fetch('example.rb'), after: revised_source }] })
      reply = Struct.new(:message, :routing, :audit, :request_id).new({ content: content }, { model: 'fixture', provider: 'fixture' }, {}, 'fixture-request')
      allow(Legion::LLM).to receive(:chat).and_return(reply)
      result = with_context(context) { Legion::Extensions::Developer::Build::Runners::Construction.construct(**arguments) }
      expect(result[:success]).to be(true), result[:reason].to_s
      task.update(status: 'task.completed')
      result
    end

    def native_material_reader(owner:, original:, saved:, context:)
      grade_task = Legion::Data::Model::Task.create(function_id: grade_function.id, tenant_id: nil, status: 'task.running')
      grade_context = context.merge(task_id: grade_task.id, function_id: grade_function.id)
      reader = Legion::Extensions::Eval::Helpers::BehaviorReceiver.new
      reader.instance_variable_set(:@owner, owner)
      reader.instance_variable_set(:@scope_ref, 'scope-1')
      reader.instance_variable_set(:@operation_id, 'grade-1')
      reader.instance_variable_set(:@context, grade_context)
      reader.instance_variable_set(:@request, original)
      reader.instance_variable_set(:@assignment,
                                   original.slice(:project_ref, :request_ref, :request_revision, :scope_ref).merge(request_digest: saved[:request_digest]))
      reader
    end
  end
end
