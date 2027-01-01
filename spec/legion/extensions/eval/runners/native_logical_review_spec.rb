# frozen_string_literal: true

require 'spec_helper'
require 'support/native_logical_review'

RSpec.describe 'Native logical review contract' do
  include_context 'with a native logical review producer'

  let(:reviewer) { Legion::Extensions::Eval::Runners::AgenticReview }

  def review(**)
    reviewer.review_output(input: 'Check the declared criteria.', output: 'A candidate result.', **native_route,
                           include_metadata: true, **)
  end

  it 'preserves ordinary native grades and actual terminal metadata on the public producer' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit)
    result = reviewer.review_output(input: 'Check the criteria.', output: 'A result.', **native_route, include_metadata: true)
    expect(result).to include(recommendation: 'approve', confidence: 0.95)
    expect(fixture.requests.size).to eq(1)
    expect(result.fetch(:metadata)).to include(request_id: a_string_matching(/\S/), tokens: hash_including(output: 16),
                                               stop: { reason: :end_turn })
    expect(result.dig(:metadata, :routing).transform_values(&:to_s)).to include(native_route)
  end

  it 'accepts exact logical pins only after public chat returns real terminal facts' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit)
    result = review
    expect(result).to include(recommendation: 'approve', confidence: 0.95)
    expect(result.fetch(:metadata)).to include(request_id: a_string_matching(/\S/), tokens: hash_including(output: 16))
    expect(result.dig(:metadata, :routing).transform_values(&:to_s)).to include(native_route)
    expect(fixture.requests.size).to eq(1)
    expect(fixture.requests.first).to include(model: native_route[:model])
    expect(fixture.callable.call_count).to eq(1)
  end

  it 'uses public messages through the real SelectionDispatch path without review controls' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit)
    public_requests = []
    dispatch_arguments = []
    allow(Legion::LLM).to receive(:chat).and_wrap_original do |method, **arguments|
      public_requests << arguments
      method.call(**arguments)
    end
    allow(Legion::LLM::Call::SelectionDispatch).to receive(:call).and_wrap_original do |method, **arguments|
      dispatch_arguments << arguments.fetch(:arguments)
      method.call(**arguments)
    end

    result = review

    expect(result).to include(recommendation: 'approve', confidence: 0.95)
    expect(public_requests).to contain_exactly(
      messages: [a_hash_including(role: 'user', content: a_string_including('Check the declared criteria.', 'A candidate result.'))],
      provider: native_route[:provider], model: native_route[:model]
    )
    expect(public_requests.first).not_to include(:message, :max_tokens, :tools, :tool_choice, :caller)
    expect(dispatch_arguments).to include(hash_including(:messages))
    expect(fixture.requests.size).to eq(1)
  end

  it 'rejects invalid JSON locally without starting a parse repair call' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit) do |_wire|
      Legion::Settings.loader.settings[:llm][:structured_output] = { retry_on_parse_failure: true, max_retries: 1 }
      ['not valid JSON', 'stop', 16]
    end
    result = review
    expect(result).to include(recommendation: 'reject', error: a_string_including('invalid review JSON'))
    expect(fixture.requests.size).to eq(1)
  end

  it 'does not qualify another native instance when the observed route differs' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit)
    result = review(instance: 'missing-instance')
    expect(result).to include(recommendation: 'reject', status: :unassessed, error: 'native_review_receipt_unverified')
    expect(fixture.requests.size).to eq(1)
  end

  it 'does not qualify a truncated native response' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit) { |_wire, grade| [grade, 'length', 16] }
    result = review
    expect(result).to include(recommendation: 'reject', status: :unassessed, error: 'native_review_receipt_unverified')
    expect(fixture.requests.size).to eq(1)
  end
  it 'leaves missing native output usage unassessed without fabricating a receipt' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit) { |_wire, grade| [grade, 'stop', nil] }
    result = review
    expect(result).to include(recommendation: 'reject')
    expect(result[:status]).to eq(:unassessed)
    expect(fixture.requests.size).to eq(1)
  end
end
