# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/helpers/implementation_evidence'
require 'open3'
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
    { schema_version: 2, scope_ref: 'other-scope', parent_ref: nil, original_request: {}, parent_source_manifest: {},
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
end

RSpec.describe 'qualified native Construction implementation custody' do
  it 'reads actual public Construction output through its real LOCAL owner and completed producer Task' do
    dependency = Gem.loaded_specs['lex-developer']
    selected = File.directory?(File.expand_path('../../../../../.ci-dependencies/lex-developer', __dir__))
    available = dependency && dependency.version >= Gem::Version.new('0.1.18')
    expect(available).to be_truthy if selected
    skip 'selected native implementation producer is unavailable' unless available

    fixture = File.expand_path('../../../../fixtures/native_implementation_material.rb', __dir__)
    Dir.mktmpdir('eval-native-implementation-') do |directory|
      environment = { 'LEGION_MODE' => 'infra', 'LEGION_DNS_BOOTSTRAP' => 'false' }
      output, error, status = Open3.capture3(environment, RbConfig.ruby, fixture, File.join(directory, 'tasks.sqlite3'))
      expect(status.success?).to be(true), error
      expect(output).to include('native-implementation-material-passed')
    end
  end
end
