# frozen_string_literal: true

require 'tmpdir'
require 'legion/llm'
require 'legion/extensions/llm/vllm'
require 'legion/extensions/llm/vllm/helpers/callable'

# Only HTTP is substituted; native request, selection and metadata run normally.
class NativeLogicalReviewFixture
  attr_reader :requests, :callable

  def initialize(route:, limit:, &responder)
    @route = route
    @requests = []
    @responder = responder
    @callable = Legion::Extensions::Llm::Vllm::Helpers::Callable.new(
      instance_cfg: { name: route.fetch(:instance), vllm_api_base: 'https://native-review.example', tier: :local },
      logger:       Logger.new(File::NULL)
    )
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/v1/chat/completions') do |environment|
        wire = Legion::JSON.load(environment.body)
        @requests << wire
        content, finish, usage = @responder ? @responder.call(wire, grade) : [grade, 'stop', 16]
        body = { model: route.fetch(:model), choices: [{ message: { role: 'assistant', content: content }, finish_reason: finish }],
                 usage: { prompt_tokens: 7, completion_tokens: usage } }
        [200, { 'content-type' => 'application/json' }, Legion::JSON.dump(body)]
      end
    end
    @callable.send(:provider).connection.connection.builder.adapter :test, stubs
    publish(limit: limit)
  end

  def grade
    Legion::JSON.dump({ recommendation: 'approve', confidence: 0.95, issues: [], explanation: 'The declared result satisfies the supplied criteria.' })
  end

  private

  def publish(limit:)
    key = Legion::Extensions::Llm::Inventory::Identity::InstanceKey.new(provider_family: @route.fetch(:provider), instance_id: @route.fetch(:instance))
    coordinator = Legion::Extensions::Llm::Inventory::ProbeCoordinator.new(instance_key: key, enqueue: ->(**) { true })
    token = Legion::Extensions::Llm::Inventory::Registry.claim_instance(instance_key: key, callable: @callable, probe_request_handle: coordinator)
    probe = Legion::Extensions::Llm::Inventory::Registry.readiness_probe_started(instance_key: key, publisher_token: token)
    operations = Legion::Extensions::Llm::Taxonomies::OPERATIONS.to_h do |operation|
      status = operation == :chat ? :supported : :unknown
      source = operation == :chat ? :provider_implementation : :absent
      [operation, Legion::Extensions::Llm::Inventory::OperationEvidence.new(operation: operation, status: status, source: source)]
    end
    draft = Legion::Extensions::Llm::Inventory::OfferingDraft.new(
      provider_native_key: @route.fetch(:model), model: @route.fetch(:model), tier: :local,
      operation_evidence: operations,
      capability_evidence: { structured_output: Legion::Extensions::Llm::Inventory::CapabilityEvidence.new(capability: :structured_output, status: :supported,
                                                                                                           source: :provider_implementation) },
      context_evidence: Legion::Extensions::Llm::Inventory::ValueEvidence.new(status: :known, value: 200_000, source: :provider_catalog),
      max_output_evidence: Legion::Extensions::Llm::Inventory::ValueEvidence.new(status: :known, value: limit, source: :provider_catalog),
      embedding_dimensions_evidence: Legion::Extensions::Llm::Inventory::ValueEvidence.new(status: :unknown, source: :absent),
      model_revision_evidence: Legion::Extensions::Llm::Inventory::ValueEvidence.new(status: :unknown, source: :absent),
      tokenizer_evidence: Legion::Extensions::Llm::Inventory::ValueEvidence.new(status: :unknown, source: :absent),
      publication_source: :provider_catalog
    )
    Legion::Extensions::Llm::Inventory::Registry.activate_instance_snapshot(publisher_token: token, instance_key: key, offerings: [draft], sequence: 0,
                                                                            probe_token: probe)
  end
end

RSpec.shared_context 'with a native logical review producer' do
  let(:native_route) { { provider: 'vllm', instance: 'logical-review', model: 'fixed-model' } }
  let(:native_limit) { 2048 }
  let(:native_current_contract) { Gem.loaded_specs.fetch('legion-llm').version >= Gem::Version.new('0.16.91') }

  around do |example|
    started = Legion::LLM.started?
    previous = Legion::Settings.loader.settings[:llm][:structured_output].dup
    Legion::Settings.merge_settings(:extensions, { llm: Legion::Extensions::Llm.default_settings })
    Legion::Extensions::Llm::Inventory::Registry.reset!
    Legion::LLM.instance_variable_set(:@started, true)
    Dir.mktmpdir('native-review-spool') do |directory|
      Legion::Settings.with_overlay(transport: { connected: false },
                                    llm:       { pipeline_enabled: true, pipeline_async_post_steps: false,
                                           metering: { spool: { path: File.join(directory, 'events.jsonl') } },
                                           structured_output: { retry_on_parse_failure: false, max_retries: 0 } }) { example.run }
    end
  ensure
    Legion::LLM.instance_variable_set(:@started, started)
    Legion::Settings.loader.settings[:llm][:structured_output] = previous
    Legion::Extensions::Llm::Inventory::Registry.reset!
  end
end
