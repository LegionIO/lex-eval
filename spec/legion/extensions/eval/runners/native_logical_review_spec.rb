# frozen_string_literal: true

require 'spec_helper'
require 'support/native_logical_review'

RSpec.describe 'Native logical review contract' do
  include_context 'with a native logical review producer'

  let(:reviewer) { Legion::Extensions::Eval::Runners::AgenticReview }

  def review(**)
    reviewer.review_output(input: 'Check the declared criteria.', output: 'A candidate result.', **native_route,
                           maximum_attempts: 1, max_tokens: native_limit, include_metadata: true, **)
  end

  it 'preserves ordinary native grades and optional terminal metadata on released and current producers' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit)
    result = reviewer.review_output(input: 'Check the criteria.', output: 'A result.', provider: native_route[:provider],
                                    model: native_route[:model], max_tokens: native_limit, include_metadata: true)
    expect(result).to include(recommendation: 'approve', confidence: 0.95)
    expect(fixture.requests.size).to eq(1)
    if native_current_contract
      expect(result.fetch(:metadata)).to include(request_id: a_string_matching(/\S/))
      expect(result.dig(:metadata, :routing).transform_values(&:to_s)).to include(native_route)
    else
      expect(result).not_to have_key(:metadata)
    end
  end

  it 'honors exact logical pins with real terminal facts or refuses legacy before provider execution' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit)
    result = review
    if native_current_contract
      expect(result).to include(recommendation: 'approve', confidence: 0.95)
      expect(result.fetch(:metadata)).to include(
        request_id: a_string_matching(/\S/),
        output_limit: { requested_max_tokens: native_limit, effective_max_tokens: native_limit }, tokens: hash_including(output: 16)
      )
      expect(result.dig(:metadata, :routing).transform_values(&:to_s)).to include(native_route)
      expect(fixture.requests.size).to eq(1)
      expect(fixture.requests.first).to include(model: native_route[:model], max_tokens: native_limit)
      expect(fixture.callable.call_count).to eq(1)
    else
      expect(result).to include(status: :unsupported, recommendation: 'reject', error: 'native_review_controls_unsupported')
      expect(fixture.requests).to be_empty
    end
  end

  it 'never starts a fresh parse repair when global retry configuration changes during the bound call' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit) do |_wire|
      Legion::Settings.loader.settings[:llm][:structured_output] = { retry_on_parse_failure: true, max_retries: 1 }
      ['not valid JSON', 'stop', 16]
    end
    result = review
    expect(result).to include(recommendation: 'reject')
    expect(fixture.requests.size).to eq(native_current_contract ? 1 : 0)
  end

  it 'does not substitute another native instance when the exact requested instance is unavailable' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit)
    result = review(instance: 'missing-instance')
    expect(result).to include(recommendation: 'reject')
    expect(fixture.requests).to be_empty
  end

  it 'does not qualify a truncated native response' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit) { |_wire, grade| [grade, 'length', 16] }
    result = review
    expect(result).to include(recommendation: 'reject')
    expect(fixture.requests.size).to eq(native_current_contract ? 1 : 0)
  end
  it 'leaves missing native output usage unassessed without fabricating a receipt' do
    fixture = NativeLogicalReviewFixture.new(route: native_route, limit: native_limit) { |_wire, grade| [grade, 'stop', nil] }
    result = review
    expect(result).to include(recommendation: 'reject')
    expect(result[:status]).to eq(native_current_contract ? :unassessed : :unsupported)
    expect(fixture.requests.size).to eq(native_current_contract ? 1 : 0)
  end
end
