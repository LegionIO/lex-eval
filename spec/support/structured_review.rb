# frozen_string_literal: true

require 'legion/llm'

RSpec.shared_context 'with a structured reviewer' do
  before do
    allow(Legion::LLM).to receive(:started?).and_return(true)
    # The real helper and its signature remain in the call path. Only the
    # actual producer operation is doubled; these tests make no service calls.
    allow(Legion::LLM).to receive(:structured).and_return(nil)
  end
end
