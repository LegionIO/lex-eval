# frozen_string_literal: true

require 'spec_helper'
require 'support/structured_review'

RSpec.describe Legion::Extensions::Eval::Runners::CodeReview, 'Mind Growth review' do
  include_context 'with a structured reviewer'

  let(:validation) { { llm_review: true, run_specs: false, quality_gate: { enabled: false } } }
  let(:request) { { code: '# fixture', spec_code: nil, context: { source: :mind_growth }, generation_id: 'trial-1' } }
  let(:approval) { { valid: true, data: { recommendation: 'approve', confidence: 0.98, explanation: 'Checked.' } } }
  let(:rejection) { { valid: true, data: { recommendation: 'reject', confidence: 0.99, explanation: 'Fails the review.' } } }
  let(:revision) { { valid: true, data: { recommendation: 'revise', confidence: 0.98, explanation: 'Needs changes.' } } }

  before do
    allow(Legion::Settings).to receive(:dig).and_call_original
    allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return(validation)
    allow(Legion::LLM).to receive(:structured).and_return(approval)
  end

  it 'preserves the original response and forwards one real review to the configured model' do
    result = described_class.review_generated(**request, review_models: [{ model: 'configured' }])
    expect(result).to include(passed: true, verdict: 'approve', code: '# fixture', spec_code: nil, generation_id: 'trial-1')
    expect(result.dig(:stages, :llm_review)).to include(passed: true, recommendation: 'approve', model: 'configured', provider: nil)
    expect(Legion::LLM).to have_received(:structured).once.with(
      hash_including(model: 'configured', messages: [a_hash_including(content: a_string_including('mind_growth', '# fixture'))])
    )
  end

  it 'respects a confident rejection despite passing the earlier checks' do
    allow(Legion::LLM).to receive(:structured).and_return(rejection)
    result = described_class.review_generated(**request)
    expect(result).to include(passed: false, verdict: 'reject', issues: ['Fails the review.'])
    expect(result.dig(:stages, :llm_review, :passed)).to be(false)
  end

  it 'declines revision requests without changing the original code' do
    allow(Legion::LLM).to receive(:structured).and_return(revision)
    result = Legion::Extensions::Eval::Client.new.review_generated(**request)
    expect(result).to include(passed: false, verdict: 'revise', code: '# fixture', issues: ['Needs changes.'])
  end

  it 'uses the configured minimum confidence for an approval' do
    allow(Legion::Extensions::Eval).to receive(:settings).and_return({ review: { minimum_confidence: 0.99 } })
    expect(described_class.review_generated(**request)).to include(passed: false, verdict: 'revise', issues: ['approval confidence 0.98 below 0.99'])
  end

  it 'keeps an unavailable spec stage from reaching a reviewer and includes the cause' do
    validation[:run_specs] = true
    allow(described_class).to receive(:run_specs).and_return({ passed: false, output: '', errors: 'runner unavailable', exit_code: -1 })
    result = described_class.review_generated(**request, spec_code: '# fixture')
    expect(result).to include(passed: false, verdict: 'revise', issues: ['specs failed: runner unavailable'])
    expect(Legion::LLM).not_to have_received(:structured)
  end

  it 'reports an unavailable LLM when required' do
    hide_const('Legion::LLM')
    result = described_class.review_generated(**request)
    expect(result).to include(passed: false, verdict: 'reject')
    expect(result.dig(:stages, :llm_review, :error)).to include('unavailable')
  end

  it 'does not dispatch to a stopped host' do
    allow(Legion::LLM).to receive(:started?).and_return(false)
    expect(described_class.review_generated(**request)).to include(passed: false, verdict: 'reject')
    expect(Legion::LLM).not_to have_received(:structured)
  end

  it 'skips model review when explicitly disabled' do
    validation[:llm_review] = false
    result = described_class.review_generated(**request)
    expect(result).to include(passed: true, verdict: 'approve')
    expect(result[:stages]).not_to have_key(:llm_review)
    expect(Legion::LLM).not_to have_received(:structured)
  end

  it 'keeps mandatory standalone checks without creating a host validation profile' do
    allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return(nil)
    result = described_class.review_generated(**request)
    expect(result).to include(passed: true, verdict: 'approve')
    expect(result[:stages].keys).to contain_exactly(:syntax, :security)
    expect(Legion::LLM).not_to have_received(:structured)
  end

  it 'counts recommendations as votes, including an absolute majority of confident rejections' do
    allow(Legion::LLM).to receive(:structured).and_return(rejection, approval, rejection)
    result = described_class.review_generated(**request, review_k: 3)
    expect(result).to include(passed: false, verdict: 'reject')
    expect(result.dig(:stages, :llm_review)).to include(k: 3, approvals: 1, rejections: 2)
    expect(Legion::LLM).to have_received(:structured).exactly(3).times
  end

  it 'requires a complete panel and a majority to approve' do
    allow(Legion::LLM).to receive(:structured).and_return(approval, rejection, approval, rejection, approval)
    expect(described_class.review_generated(**request, review_k: 2)).to include(passed: false, verdict: 'revise')
    expect(described_class.review_generated(**request, review_k: 3)).to include(passed: true, verdict: 'approve')
    expect(Legion::LLM).to have_received(:structured).exactly(5).times
  end

  it 'keeps an incomplete panel from approving and never substitutes an extra reviewer' do
    allow(Legion::LLM).to receive(:structured).and_return(approval, { valid: false, error: 'incomplete' }, approval)
    result = described_class.review_generated(**request, review_k: 3)
    expect(result).to include(passed: false, verdict: 'reject')
    expect(result[:issues].join).to include('incomplete')
    expect(Legion::LLM).to have_received(:structured).exactly(3).times
  end

  it 'fails an invalid reviewer count without a model request' do
    expect(described_class.review_generated(**request, review_k: 0)).to include(passed: false, verdict: 'reject')
    expect(Legion::LLM).not_to have_received(:structured)
  end

  it 'does not skip a required Factory quality gate when unavailable' do
    validation[:quality_gate] = { enabled: true }
    hide_const('Legion::Extensions::Factory::Helpers::QualityGate')
    result = described_class.review_generated(**request)
    expect(result).to include(passed: false, verdict: 'reject')
    expect(result.dig(:stages, :quality_gate)).to include(pass: false, error: 'lex-factory unavailable')
  end

  context 'when Factory is installed' do
    let(:quality_gate) { Module.new { def self.score(**); end } }

    before do
      stub_const('Legion::Extensions::Factory::Helpers::QualityGate', quality_gate)
      allow(quality_gate).to receive(:score).and_return({ pass: false, aggregate: 0.78, threshold: 0.85 })
    end

    it 'blocks a failed required quality gate' do
      validation[:quality_gate] = { enabled: true, threshold: 0.85 }
      expect(described_class.review_generated(**request)).to include(passed: false, verdict: 'revise')
      expect(quality_gate).to have_received(:score).with(hash_including(threshold: 0.85))
    end

    it 'records a failure without a fabricated score' do
      validation[:quality_gate] = { enabled: true }
      allow(quality_gate).to receive(:score).and_raise(IOError, 'unavailable')
      result = described_class.review_generated(**request)
      expect(result).to include(passed: false, verdict: 'reject')
      expect(result.dig(:stages, :quality_gate)).to eq(pass: false, error: 'unavailable')
    end

    it 'keeps an optional installed score advisory' do
      validation.delete(:quality_gate)
      result = described_class.review_generated(**request)
      expect(result).to include(passed: true, verdict: 'approve')
      expect(result[:issues].join).to include('quality gate failed')
    end

    it 'does not run a disabled quality gate' do
      expect(described_class.review_generated(**request)).to include(passed: true, verdict: 'approve')
      expect(quality_gate).not_to have_received(:score)
    end
  end
end
