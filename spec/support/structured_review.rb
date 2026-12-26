# frozen_string_literal: true

RSpec.shared_context 'with a structured reviewer' do
  before do
    stub_const('Legion::LLM', Module.new do
      def self.structured(messages:, schema:, **); end
      def self.started? = true
    end)
    stub_const('Legion::LLM::Helper', Module.new do
      def llm_connected? = Legion::LLM.started?
      def llm_structured(messages:, schema:, **) = Legion::LLM.structured(messages: messages, schema: schema, **)
    end)
  end
end
