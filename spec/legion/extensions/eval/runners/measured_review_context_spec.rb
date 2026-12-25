# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Eval::Runners::CodeReview, 'measured review context' do
  let(:client) do
    Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new(evidence: true), measured_review_context: true)
  end
  let(:code) { 'module MeasuredReviewFixture; def self.value = 4; end' }
  let(:suite) { "RSpec.describe(MeasuredReviewFixture) { it('private assertion') { expect(described_class.value).to eq(4) } }" }
  let(:context) { { source_change: { path: 'lib/fixture.rb', before_sha256: 'a' * 64, after_sha256: 'b' * 64 } } }
  let(:validation) { { run_specs: true, llm_review: true, quality_gate: { enabled: false } } }
  let(:review) { { recommendation: 'approve', confidence: 0.9, issues: [], explanation: 'The supplied output meets the requirements.' } }

  around do |example|
    Legion::Settings.with_overlay(codegen: { self_generate: { validation: validation } }) { example.run }
  end

  before do
    allow(Legion::Extensions::Eval::Runners::AgenticReview).to receive(:review_output).and_return(review)
  end

  it 'passes actual sanitized native measurements through the existing context while preserving complete code' do
    result = client.review_generated(code: code, spec_code: suite, context: context)

    expect(Legion::Extensions::Eval::Runners::AgenticReview).to have_received(:review_output).with(
      hash_including(
        output: code,
        input:  hash_including(
          source_change:          context[:source_change],
          native_measured_stages: {
            syntax: { passed: true }, security: { passed: true },
            specs: { passed: true, exit_code: 0, evidence: result.dig(:stages, :specs, :evidence) }
          }
        )
      )
    )
    expect(result).to include(passed: true, code: code, spec_code: suite)
    expect(context.keys).to eq([:source_change])
  end

  it 'does not forward raw assertions, descriptions or stage error text as measurements' do
    captured = nil
    allow(Legion::Extensions::Eval::Runners::AgenticReview).to receive(:review_output) do |input:, **|
      captured = input
      review
    end
    client.review_generated(code: code, spec_code: suite, context: context)

    measured = captured[:native_measured_stages]
    expect(measured[:specs].keys).to contain_exactly(:passed, :exit_code, :evidence)
    expect(measured[:syntax].keys).to eq([:passed])
    expect(measured[:security].keys).to eq([:passed])
    expect(measured.to_s).not_to include('private assertion', 'expect(', 'description', 'backtrace', 'output')
    expect(measured.dig(:specs, :evidence, :counts, :errors)).to eq(0)
  end

  it 'replaces reserved claims with measured stages without mutating supplied context' do
    context['native_measured_stages'] = { approval_claim: true }
    context[:native_measured_stages] = { approval_claim: true }
    captured = nil
    allow(Legion::Extensions::Eval::Runners::AgenticReview).to receive(:review_output) do |input:, **|
      captured = input
      review
    end
    client.review_generated(code: code, spec_code: suite, context: context)

    expect(captured).not_to have_key('native_measured_stages')
    expect(captured[:native_measured_stages]).not_to have_key(:approval_claim)
    expect(context[:native_measured_stages]).to eq(approval_claim: true)
  end

  it 'leaves defaults and payload or string opt-ins unchanged' do
    receivers = [Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new),
                 Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new, measured_review_context: 'true')]
    receivers.each do |receiver|
      receiver.review_generated(code: code, spec_code: suite, context: context, measured_review_context: true)
    end

    expect(Legion::Extensions::Eval::Runners::AgenticReview).to have_received(:review_output)
      .with(hash_including(input: context, output: code)).twice
  end

  it 'does not accept the context opt-in as permission to execute specs' do
    expect(Process).not_to receive(:spawn)
    receiver = Legion::Extensions::Eval::Client.new(measured_review_context: true)
    result = receiver.review_generated(code: code, spec_code: suite, context: context)

    expect(result[:passed]).to be false
    expect(Legion::Extensions::Eval::Runners::AgenticReview).not_to have_received(:review_output)
  end

  it 'does not call model review after an actual failed behavioral check' do
    context[:native_measured_stages] = { specs: { passed: true } }
    result = client.review_generated(code: code.sub('= 4', '= 5'), spec_code: suite, context: context)

    expect(result[:passed]).to be false
    expect(Legion::Extensions::Eval::Runners::AgenticReview).not_to have_received(:review_output)
  end

  it 'keeps an independent rejection effective when behavioral measurements pass' do
    context[:verdict] = 'approve'
    context[:approved] = true
    review[:recommendation] = 'reject'
    review[:confidence] = 1.0
    result = client.review_generated(code: code, spec_code: suite, context: context)

    expect(result.dig(:stages, :specs, :passed)).to be true
    expect(result[:passed]).to be false
    expect(result[:verdict]).not_to eq('approve')
  end
end
