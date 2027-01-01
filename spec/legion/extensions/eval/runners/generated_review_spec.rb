# frozen_string_literal: true

require 'spec_helper'
require 'support/structured_review'

RSpec.describe Legion::Extensions::Eval::Runners::CodeReview, 'Mind Growth review' do
  include_context 'with a structured reviewer'

  let(:validation) { { llm_review: true, run_specs: false, quality_gate: { enabled: false } } }
  let(:request) { { code: '# fixture', spec_code: nil, context: { source: :mind_growth }, generation_id: 'trial-1' } }
  let(:approval) { { recommendation: 'approve', confidence: 0.98, explanation: 'Checked.' } }
  let(:rejection) { { recommendation: 'reject', confidence: 0.99, explanation: 'Fails the review.' } }
  let(:revision) { { recommendation: 'revise', confidence: 0.98, explanation: 'Needs changes.' } }
  let(:review_response_data) { approval }

  before do
    allow(Legion::Settings).to receive(:dig).and_call_original
    allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return(validation)
  end

  it 'preserves the original response and forwards one real review to the configured model' do
    result = described_class.review_generated(**request, review_models: [{ model: 'configured' }])
    expect(result).to include(passed: true, verdict: 'approve', code: '# fixture', spec_code: nil, generation_id: 'trial-1')
    expect(result.dig(:stages, :llm_review)).to include(passed: true, recommendation: 'approve', model: 'configured', provider: nil)
    expect(Legion::LLM).to have_received(:chat).once.with(
      messages: [a_hash_including(role: 'user', content: a_string_including('mind_growth', '# fixture'))], model: 'configured'
    )
  end

  it 'respects a confident rejection despite passing the earlier checks' do
    allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(data: rejection))
    result = described_class.review_generated(**request)
    expect(result).to include(passed: false, verdict: 'reject', issues: ['Fails the review.'])
    expect(result.dig(:stages, :llm_review, :passed)).to be(false)
  end

  it 'declines revision requests without changing the original code' do
    allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(data: revision))
    result = Legion::Extensions::Eval::Client.new.review_generated(**request)
    expect(result).to include(passed: false, verdict: 'revise', code: '# fixture', issues: ['Needs changes.'])
  end

  it 'uses the configured minimum confidence for an approval' do
    Legion::Settings.with_overlay(extensions: { eval: { review: { minimum_confidence: 0.99 } } }) do
      expect(described_class.review_generated(**request)).to include(passed: false, verdict: 'revise', issues: ['approval confidence 0.98 below 0.99'])
    end
  end

  it 'keeps an unavailable spec stage from reaching a reviewer and includes the cause' do
    validation[:run_specs] = true
    allow_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).to receive(:run_specs)
      .and_return({ passed: false, output: '', errors: 'runner unavailable', exit_code: -1 })
    result = described_class.review_generated(**request, spec_code: '# fixture')
    expect(result).to include(passed: false, verdict: 'revise', issues: ['specs failed: runner unavailable'])
    expect(Legion::LLM).not_to have_received(:chat)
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
    expect(Legion::LLM).not_to have_received(:chat)
  end

  it 'skips model review when explicitly disabled' do
    validation[:llm_review] = false
    result = described_class.review_generated(**request)
    expect(result).to include(passed: true, verdict: 'approve')
    expect(result[:stages]).not_to have_key(:llm_review)
    expect(Legion::LLM).not_to have_received(:chat)
  end

  it 'keeps mandatory standalone checks without creating a host validation profile' do
    allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return(nil)
    result = described_class.review_generated(**request)
    expect(result).to include(passed: true, verdict: 'approve')
    expect(result[:stages].keys).to contain_exactly(:syntax, :security)
    expect(Legion::LLM).not_to have_received(:chat)
  end

  it 'counts recommendations as votes, including an absolute majority of confident rejections' do
    allow(Legion::LLM).to receive(:chat).and_return(
      typed_review_response(data: rejection), typed_review_response(data: approval), typed_review_response(data: rejection)
    )
    result = described_class.review_generated(**request, review_k: 3)
    expect(result).to include(passed: false, verdict: 'reject')
    expect(result.dig(:stages, :llm_review)).to include(k: 3, approvals: 1, rejections: 2)
    expect(Legion::LLM).to have_received(:chat).exactly(3).times
  end

  it 'requires a complete panel and a majority to approve' do
    allow(Legion::LLM).to receive(:chat).and_return(
      typed_review_response(data: approval), typed_review_response(data: rejection), typed_review_response(data: approval),
      typed_review_response(data: rejection), typed_review_response(data: approval)
    )
    expect(described_class.review_generated(**request, review_k: 2)).to include(passed: false, verdict: 'revise')
    expect(described_class.review_generated(**request, review_k: 3)).to include(passed: true, verdict: 'approve')
    expect(Legion::LLM).to have_received(:chat).exactly(5).times
  end

  it 'keeps an incomplete panel from approving and never substitutes an extra reviewer' do
    allow(Legion::LLM).to receive(:chat).and_return(
      typed_review_response(data: approval), typed_review_response(content: 'incomplete'), typed_review_response(data: approval)
    )
    result = described_class.review_generated(**request, review_k: 3)
    expect(result).to include(passed: false, verdict: 'reject')
    expect(result[:issues].join).to include('incomplete')
    expect(Legion::LLM).to have_received(:chat).exactly(3).times
  end

  it 'fails an invalid reviewer count without a model request' do
    expect(described_class.review_generated(**request, review_k: 0)).to include(passed: false, verdict: 'reject')
    expect(Legion::LLM).not_to have_received(:chat)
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
    let(:scores) { { completeness: 1.0, correctness: nil, quality: approval[:confidence], security: 1.0 } }

    before do
      stub_const('Legion::Extensions::Factory::Helpers::QualityGate', quality_gate)
      allow(quality_gate).to receive(:score).and_return({ pass: false, aggregate: 0.78, threshold: 0.85, scores: scores })
    end

    it 'blocks a failed required quality gate' do
      validation[:quality_gate] = { enabled: true, threshold: 0.85 }
      expect(described_class.review_generated(**request)).to include(passed: false, verdict: 'revise')
      expect(quality_gate).to have_received(:score).with(hash_including(threshold: 0.85))
    end

    it 'requests a revision when only the missing spec would have cleared a required threshold' do
      validation.merge!(run_specs: true, quality_gate: { enabled: true, threshold: 0.9 })
      approval[:confidence] = 0.6
      expect(quality_gate).to receive(:score).with(completeness: 1.0, correctness: nil, quality: 0.6, security: 1.0, threshold: 0.9)
                                             .and_return({ pass: false, aggregate: 0.8769, threshold: 0.9, scores: scores.merge(quality: 0.6) })
      result = described_class.review_generated(**request)
      expect(result).to include(passed: false, verdict: 'revise')
      expect(result[:stages]).not_to have_key(:specs)
    end

    it 'can still approve the completed stages without an optional model review or suite' do
      validation.merge!(llm_review: false, quality_gate: { enabled: true })
      expect(quality_gate).to receive(:score).with(completeness: 1.0, correctness: nil, quality: nil, security: 1.0)
                                             .and_return({ pass: true, aggregate: 1.0, threshold: 0.8, scores: scores.merge(quality: nil) })
      expect(described_class.review_generated(**request)).to include(passed: true, verdict: 'approve')
      expect(Legion::LLM).not_to have_received(:chat)
    end

    it 'keeps a passing supplied suite distinct from a missing suite' do
      validation.merge!(run_specs: true, quality_gate: { enabled: true })
      allow_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).to receive(:run_specs).and_return({ passed: true })
      expect(quality_gate).to receive(:score).with(completeness: 1.0, correctness: 1.0, quality: 0.98, security: 1.0)
                                             .and_return({ pass: true, aggregate: 0.996, threshold: 0.8 })
      expect(described_class.review_generated(**request, spec_code: '# reviewed')).to include(passed: true, verdict: 'approve')
    end

    it 'keeps a zero-confidence review in the score and requires the reviewer to approve' do
      approval[:confidence] = 0.0
      validation[:quality_gate] = { enabled: true, threshold: 0.0 }
      expect(quality_gate).to receive(:score).with(completeness: 1.0, correctness: nil, quality: 0.0, security: 1.0, threshold: 0.0)
                                             .and_return({ pass: true, aggregate: 0.6923, threshold: 0.0, scores: scores.merge(quality: 0.0) })
      expect(described_class.review_generated(**request)).to include(passed: false, verdict: 'revise')
    end

    it 'cannot approve an opaque partial score even if the gate claims a pass' do
      validation[:quality_gate] = { enabled: true }
      [nil, scores.except(:correctness), scores.merge(correctness: 1.0)].each do |reported|
        allow(quality_gate).to receive(:score).and_return({ pass: true, aggregate: 1.0, scores: reported }.compact)
        result = described_class.review_generated(**request)
        expect(result).to include(passed: false, verdict: 'reject')
        expect(result.dig(:stages, :quality_gate, :error)).to include('partial reviews')
      end
    end

    it 'withholds an incompatible partial score and preserves advisory behavior with an older Factory' do
      allow(quality_gate).to receive(:score).and_return({ pass: false, aggregate: 0.646, threshold: 0.8, scores: { correctness: 0.0 } })
      validation[:quality_gate] = { enabled: true }
      result = described_class.review_generated(**request)
      expect(result).to include(passed: false, verdict: 'reject')
      expect(result.dig(:stages, :quality_gate)).to eq(pass: false, error: 'partial reviews require lex-factory 0.1.9 or later')
      validation.delete(:quality_gate)
      expect(described_class.review_generated(**request)).to include(passed: true, verdict: 'approve')
    end

    it 'explains why a required gate could not score any observed checks' do
      validation[:quality_gate] = { enabled: true }
      allow(quality_gate).to receive(:score).and_return({ pass: false, aggregate: nil, scores: scores })
      result = described_class.review_generated(**request)
      expect(result).to include(passed: false, verdict: 'reject')
      expect(result.dig(:stages, :quality_gate)).to eq(pass: false, error: 'no observed check has positive weight')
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
