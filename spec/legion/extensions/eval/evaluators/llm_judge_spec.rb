# frozen_string_literal: true

require 'spec_helper'
require 'support/structured_review'

RSpec.describe Legion::Extensions::Eval::Evaluators::LlmJudge do
  include_context 'with a structured reviewer'

  let(:config) { { template: 'Rate this: {{input}} -> {{output}} (expected: {{expected}})', threshold: 0.7 } }
  let(:evaluator) { described_class.new(name: 'test_judge', config: config) }
  let(:grade) { { score: 0.85, passed: true, explanation: 'Well grounded.', evidence: ['quote 1'] } }
  let(:row) { { input: 'question', output: 'answer', expected: 'reference' } }

  before { allow(Legion::LLM).to receive(:structured).and_return({ valid: true, data: grade }) }

  it 'sends a single structured request with the rendered template and reads the validated data' do
    expect(evaluator.evaluate(**row)).to eq(grade)
    expect(Legion::LLM).to have_received(:structured).once.with(
      messages: [{ role: 'user', content: 'Rate this: question -> answer (expected: reference)' }],
      schema:   described_class::JUDGE_SCHEMA,
      intent:   { capability: :reasoning },
      caller:   hash_including(extension: 'lex-eval', operation: 'judge', requested_by: hash_including(type: :service))
    )
  end

  it 'renders literal placeholder text and backslashes in a supplied value only once' do
    evaluator.evaluate(**row, input: '{{output}}', output: '\\1')
    expect(Legion::LLM).to have_received(:structured).with(
      hash_including(messages: [{ role: 'user', content: 'Rate this: {{output}} -> \\1 (expected: reference)' }])
    )
  end

  it 'retains an explicit negative grade with optional evidence absent' do
    allow(Legion::LLM).to receive(:structured).and_return({ valid: true, data: grade.except(:evidence).merge(score: 0.3, passed: false) })
    expect(evaluator.evaluate(**row)).to include(score: 0.3, passed: false, evidence: [])
  end

  it 'keeps the fractional average when both scores arrive as JSON integers' do
    allow(Legion::LLM).to receive(:structured).and_return(
      { valid: true, data: grade.merge(score: 1) }, { valid: true, data: grade.merge(score: 0, passed: false) }
    )
    report = Legion::Extensions::Eval::Client.new.run_evaluation(evaluator_name: 'qa_correctness', inputs: [row, row.merge(output: 'other')])
    expect(report[:summary]).to include(passed: 1, failed: 1, avg_score: 0.5)
  end

  it 'supports the documented criteria through the public client' do
    report = Legion::Extensions::Eval::Client.new.run_evaluation(
      evaluator_name: 'accuracy', evaluator_config: { type: :llm_judge, criteria: 'factual correctness' }, inputs: [row]
    )
    expect(report[:summary]).to include(passed: 1, avg_score: 0.85)
    expect(Legion::LLM).to have_received(:structured).once.with(
      hash_including(messages: [hash_including(content: a_string_including('factual correctness', 'question', 'answer', 'reference'))])
    )
  end

  it 'gives no credit to missing, truncated or malformed structured output' do
    replies = [nil, grade, { valid: false, data: grade, raw: 'Score: 10/10' }, { valid: true, data: nil }]
    replies.each do |reply|
      allow(Legion::LLM).to receive(:structured).and_return(reply)
      expect(evaluator.evaluate(**row)).to include(score: 0.0, passed: false, reason: :unverified_judgment)
    end
    expect(Legion::LLM).to have_received(:structured).exactly(replies.size).times
  end

  it 'requires a finite normalized score, boolean decision, explanation and valid evidence' do
    [{ score: '0.9' }, { score: -1 }, { score: 1.1 }, { score: Float::NAN }, { passed: nil },
     { passed: 'true' }, { explanation: ' ' }, { evidence: ['a', nil] }].each do |invalid|
      allow(Legion::LLM).to receive(:structured).and_return({ valid: true, data: grade.merge(invalid) })
      expect(evaluator.evaluate(**row)).to include(score: 0.0, passed: false, reason: :unverified_judgment)
    end
  end

  it 'does not grade an absent answer, a missing required reference or an empty evaluator' do
    expect(evaluator.evaluate(**row, output: nil)).to include(score: 0.0, passed: false)
    config[:requires_expected] = true
    expect(evaluator.evaluate(**row, expected: nil)).to include(score: 0.0, passed: false)
    expect(described_class.new(name: 'empty').evaluate(**row)).to include(score: 0.0, passed: false)
    expect(Legion::LLM).not_to have_received(:structured)
  end

  it 'does not dispatch to a stopped or unavailable service' do
    allow(Legion::LLM).to receive(:started?).and_return(false)
    expect(evaluator.evaluate(**row)).to include(score: 0.0, passed: false)
    hide_const('Legion::LLM::Helper')
    expect(evaluator.evaluate(**row)).to include(score: 0.0, passed: false)
    expect(Legion::LLM).not_to have_received(:structured)
  end

  it 'reports a failed request without assigning a default grade' do
    allow(Legion::LLM).to receive(:structured).and_raise(IOError, 'unavailable')
    expect(evaluator.evaluate(**row)).to include(score: 0.0, passed: false, reason: :unverified_judgment)
    expect(Legion::LLM).to have_received(:structured).once
  end

  it 'surfaces an incompatible framework signature' do
    allow(Legion::LLM).to receive(:structured).and_raise(ArgumentError, 'missing messages')
    expect { evaluator.evaluate(**row) }.to raise_error(ArgumentError, 'missing messages')
  end
end
