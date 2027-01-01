# frozen_string_literal: true

require 'legion/llm'

RSpec.shared_context 'with a structured reviewer' do
  let(:review_response_data) do
    { confidence: 0.92, recommendation: 'approve', issues: [], explanation: 'Output is well-structured.' }
  end
  let(:review_response_routing) { { provider: :vllm, instance: 'reviewer', model: 'reviewer' } }

  def typed_review_response(data: review_response_data, content: nil, routing: review_response_routing, request_id: 'req-review',
                            tokens: { input: 7, output: 16 }, stop: { reason: 'stop' })
    Legion::LLM::Inference::Response.build(
      request_id:      request_id,
      conversation_id: 'review-conversation',
      message:         { role: :assistant, content: content || Legion::JSON.dump(data) },
      routing:         routing,
      tokens:          tokens,
      stop:            stop
    )
  end

  before do
    allow(Legion::LLM).to receive(:started?).and_return(true)
    # The public typed response stays in the call path. Only the actual
    # producer operation is doubled; these tests make no service calls.
    allow(Legion::LLM).to receive(:chat) { typed_review_response }
  end
end
