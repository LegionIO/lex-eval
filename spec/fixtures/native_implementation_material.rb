# frozen_string_literal: true

# Invoked only by the full RSpec suite with a qualified SDK and disposable stores.
require 'legion/data'
require 'rspec/mocks/standalone'

module NativeImplementationMaterial
  include RSpec::Mocks::ExampleMethods
  extend self

  def check(value:, **)
    raise 'native implementation material contract failed' unless value
  end

  def source(**) = "module Example\n  def self.call(value:) = value\nend\n"
  def revised(**) = "module Example\n  def self.call(value:) = value + 1\nend\n"

  def register(extension:, namespace:, name:, **)
    owner = Legion::Data::Model::Extension.create(name: extension)
    runner = Legion::Data::Model::Runner.create(extension_id: owner.id, namespace: namespace)
    Legion::Data::Model::Function.create(runner_id: runner.id, name: name)
  end

  def request(construct_id:, grade_id:, **)
    digest = Digest::SHA256.hexdigest(source)
    {
      schema: 1, project_ref: 'project-1', request_ref: 'request-1', request_revision: 1, scope_ref: 'scope-1',
      request_kind: 'construct', construction_policy: 'artifact_only',
      materials: [{ reference: 'original-source', role: 'source', byte_length: source.bytesize, sha256: digest }],
      source_manifest: { schema: 1, revision: 1, source_set_digest: Digest::SHA256.hexdigest('original source manifest'),
                         entries: [{ path: 'example.rb', role: 'source', mode: '100644', material_ref: 'original-source',
                                     byte_length: source.bytesize, sha256: digest }] },
      permitted_edits: [{ action: 'replace', path: 'example.rb', prior_digest: digest }],
      initial_assignment: { operation_id: 'construct-1', max_bytes: 32_768 },
      operations: {
        'construct-1': {
          action: 'construct', destination: { function_id: construct_id }, input_ref: 'construct-input', effect_receipt_ref: 'construct-effect',
          materials: ['original-source'],
          exec_manifest: { schema_version: 1, entries: [{ path: 'example.rb', role: 'source', mode: 0o644 }],
                           entry: 'example.rb', receiver: 'Example', method: 'call', calling_convention: 'keyword', dependencies: [] },
          context: { schema: 1, required: true, max_bytes: 4096,
                     items: [{ label: 'example.rb', reference: 'original-source', role: 'source', digest: digest, byte_length: source.bytesize }] },
          outputs: { candidate:      { reference: 'candidate-1', role: 'candidate', max_bytes: 65_536, expected_absence: true },
                     implementation: { reference: 'implementation-1', role: 'implementation', max_bytes: 65_536, expected_absence: true } }
        },
        'grade-1':     { action: 'grade', destination: { function_id: grade_id }, input_ref: 'grade-input', effect_receipt_ref: 'grade-effect',
                     materials: %w[candidate-1 implementation-1], outputs: {} }
      }
    }
  end

  def with_context(context:, **)
    previous = Thread.current[:legion_context]
    Thread.current[:legion_context] = context
    yield
  ensure
    Thread.current[:legion_context] = previous
  end

  def record_request(owner:, original:, context:, task:, **)
    saved = with_context(context: context) do
      owner.record_request(project_ref: 'project-1', request_ref: 'request-1', revision: 1, request: original, expected_revision: nil,
                           initial_materials: [{ reference: 'original-source', role: 'source', bytes: source }], task_context: context)
    end
    check(value: saved[:success])
    assigned = with_context(context: context) { owner.commit_initial_assignment(project_ref: 'project-1', request_ref: 'request-1', task_context: context) }
    check(value: assigned[:success])
    arguments = assigned.slice(:scope_ref, :operation_id, :input_ref, :input_digest)
    task.update(function_args: Legion::JSON.dump(arguments))
    [saved, arguments]
  end

  def construct(arguments:, context:, task:, **)
    content = Legion::JSON.dump({ format: 'whole_file', edits: [{ path: 'example.rb', before: source, after: revised }] })
    reply = Struct.new(:message, :routing, :audit, :request_id).new({ content: content }, { model: 'fixture', provider: 'fixture' }, {}, 'fixture-request')
    expect(Legion::LLM).to receive(:chat).once.and_return(reply)
    result = with_context(context: context) { Legion::Extensions::Developer::Build::Runners::Construction.construct(**arguments) }
    check(value: result[:success])
    task.update(status: 'task.completed')
    result
  end

  def read_implementation(owner:, original:, saved:, context:, grade_id:, result:, task:, **)
    grade_task = Legion::Data::Model::Task.create(function_id: grade_id, tenant_id: nil, status: 'task.running')
    reader = Legion::Extensions::Eval::Helpers::BehaviorReceiver.new
    assigned = original.slice(:project_ref, :request_ref, :request_revision, :scope_ref).merge(request_digest: saved[:request_digest])
    { owner: owner, scope_ref: 'scope-1', operation_id: 'grade-1', context: context.merge(task_id: grade_task.id, function_id: grade_id),
      request: original, assignment: assigned }.each do |key, value|
      reader.instance_variable_set("@#{key}", value)
    end
    reference = { reference: result[:implementation_ref], digest: result[:implementation_digest] }
    read = reader.read_reference(reference: reference, expectation: { scope_ref: 'scope-1' })
    check(value: read && read[:success] && read[:native_task_ref] == task.id && read[:operation_id] == 'construct-1')
    check(value: Legion::JSON.load(read[:material])[:manifest][:entries].first[:bytes] == revised)
    check(value: reader.read_reference(reference: reference.merge(digest: 'f' * 64), expectation: {}).nil?)
    check(value: Legion::Data::Model::Local::Developer::Effect.on.one?)
  end

  def exercise(**)
    function = register(extension: 'developer_build', namespace: 'Legion::Extensions::Developer::Build::Runners::Construction', name: 'construct')
    grade = register(extension: 'eval', namespace: 'Legion::Extensions::Eval::Runners::Behavior', name: 'grade')
    task = Legion::Data::Model::Task.create(function_id: function.id, tenant_id: nil, status: 'task.running')
    context = { task_id: task.id, function_id: function.id, principal_id: 'process-owner', principal_type: :human,
                principal_source: :process, operation_owner: :process }
    owner = Legion::Extensions::Developer::Helpers::LocalProjectRequest
    original = request(construct_id: function.id, grade_id: grade.id)
    saved, arguments = record_request(owner: owner, original: original, context: context, task: task)
    result = construct(arguments: arguments, context: context, task: task)
    read_implementation(owner: owner, original: original, saved: saved, context: context, grade_id: grade.id, result: result, task: task)
  end

  def setup_data(database_path:, **)
    previous = Legion::Settings[:data]
    profile = { adapter: 'sqlite', connected: false, creds: { database: database_path }, max_connections: 2, dev_fallback: false,
                tenant_id: nil, local: { enabled: false }, cache: { auto_enable: false, static_cache: false },
                models: { loaded: false }, migrations: { ran: false } }
    Legion::Settings.loader.settings[:data] = Legion::Settings::DeepMerge.deep_merge(previous, profile)
    Legion::Data.setup_global
    previous
  end

  def run(database_path:, **)
    previous = setup_data(database_path: database_path)
    require 'legion'
    require 'legion/fleet/settings'
    require 'legion/llm'
    require 'legion/extensions/exec'
    require 'legion/extensions/developer'
    require 'legion/extensions/eval/helpers/behavior_receiver'

    Legion::Settings.with_overlay(
      fleet:      Legion::Fleet::Settings::FLEET_DEFAULTS,
      extensions: { developer: { custody: { enabled: false, local_enabled: true, max_material_bytes: 1_048_576, max_manifest_entries: 1024 },
                                 build:   { enabled: true, service_enabled: true } }, exec: Legion::Extensions::Exec.default_settings }
    ) do
      Legion::Data::Local.setup(database: "#{database_path}.local")
      RSpec::Mocks.with_temporary_scope { exercise }
    ensure
      Legion::Data::Local.shutdown
    end
    puts 'native-implementation-material-passed'
  ensure
    Legion::Data.shutdown
    Legion::Settings.loader.settings[:data] = previous if previous
    Thread.current[:legion_context] = nil
  end
end

NativeImplementationMaterial.run(database_path: ARGV.fetch(0))
