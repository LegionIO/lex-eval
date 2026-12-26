# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Eval::Runners::CodeReview, 'behavioral measurement' do
  let(:client) { Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new(evidence: true)) }
  let(:code) { 'module BehaviorFixture; def self.value = 5; end' }
  let(:suite) { "RSpec.describe(BehaviorFixture) { it('has the required value') { expect(described_class.value).to eq(5) } }" }
  let(:validation) { { run_specs: true, llm_review: true, quality_gate: { enabled: true } } }

  around do |example|
    Legion::Settings.with_overlay(codegen: { self_generate: { validation: validation } }) { example.run }
  end

  it 'executes native behavioral checks without model review or an approval result' do
    expect(Legion::Extensions::Eval::Runners::AgenticReview).not_to receive(:review_output)
    result = client.evaluate_behavior(code: code, spec_code: suite)

    expect(result.keys).to contain_exactly(:passed, :stages)
    expect(result[:passed]).to be true
    expect(result[:stages].keys).to contain_exactly(:syntax, :security, :specs)
    expect(result.dig(:stages, :specs, :evidence, :counts)).to eq(examples: 1, passed: 1, failures: 0, pending: 0, errors: 0)
    expect(result.dig(:stages, :specs, :evidence, :pid)).to be_positive
  end

  it 'preserves an actually failed measurement without granting approval' do
    result = client.evaluate_behavior(code: code.sub('= 5', '= 6'), spec_code: suite)

    expect(result.keys).to contain_exactly(:passed, :stages)
    expect(result[:passed]).to be false
    expect(result.dig(:stages, :specs)).to include(passed: false, exit_code: 1)
    expect(result.dig(:stages, :specs, :evidence, :examples)).to contain_exactly(id: match(/\A[0-9a-f]{64}\z/), status: 'failed')
  end

  it 'requires constructor trust and never accepts runner arguments as permission' do
    expect(Process).not_to receive(:spawn)
    receivers = [described_class, Legion::Extensions::Eval::Client.new,
                 Legion::Extensions::Eval::Client.new(trusted_specs: 'true'), Legion::Extensions::Eval::Client.new(trusted_specs: true)]
    receivers.each do |receiver|
      expect(receiver.evaluate_behavior(code: code, spec_code: suite, trusted_specs: true))
        .to eq(passed: false, stages: {}, reason: :spec_operation_required)
    end
  end

  it 'preserves the host execution switch even for trusted callers' do
    expect(Process).not_to receive(:spawn)
    [false, 'true'].each do |switch|
      validation[:run_specs] = switch
      expect(client.evaluate_behavior(code: code, spec_code: suite))
        .to eq(passed: false, stages: {}, reason: :spec_execution_disabled)
    end
  end

  it 'rejects empty or malformed behavioral inputs before launching a child' do
    expect(Process).not_to receive(:spawn)
    [nil, '', ' ', {}].each do |spec|
      expect(client.evaluate_behavior(code: code, spec_code: spec))
        .to eq(passed: false, stages: {}, reason: :invalid_behavior_input)
    end
  end

  it 'always performs the existing syntax check before executing behavior' do
    validation[:syntax_check] = false
    expect(Process).not_to receive(:spawn)
    result = client.evaluate_behavior(code: 'def invalid(', spec_code: suite)

    expect(result[:passed]).to be false
    expect(result[:stages].keys).to eq([:syntax])
    expect(result.dig(:stages, :syntax, :passed)).to be false
  end

  it 'stops at the existing security check without executing the rejected code' do
    expect(Process).not_to receive(:spawn)
    result = client.evaluate_behavior(code: 'eval("1 + 1")', spec_code: suite)

    expect(result[:passed]).to be false
    expect(result[:stages].keys).to contain_exactly(:syntax, :security)
    expect(result.dig(:stages, :security, :passed)).to be false
  end
end
