# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'
require 'legion/extensions/eval/helpers/check_vector_evaluation'

RSpec.describe Legion::Extensions::Eval::Helpers::CheckVectorEvaluation, 'vector evidence classification' do
  let(:runner) { Legion::Extensions::Eval::Helpers::SpecRunner.new(evidence: true) }
  let(:client) { Legion::Extensions::Eval::Client.new(spec_runner: runner) }
  let(:evaluator) { described_class.new(evaluator: client) }

  let(:correct_source) { 'module VectorClassificationFixture; def self.answer = 42; end' }
  let(:wrong_source) { 'module VectorClassificationFixture; def self.answer = 99; end' }
  let(:exception_source) { "module VectorClassificationFixture; def self.answer; raise RuntimeError, 'verifier unavailable'; end; end" }
  let(:prelude) { "# frozen_string_literal: true\n" }
  let(:spec_code) do
    <<~RUBY
      RSpec.describe VectorClassificationFixture do
        it('behavioral check') { expect(described_class.answer).to eq(42) }
      end
    RUBY
  end
  let(:spec_sha256) { Digest::SHA256.hexdigest(spec_code) }
  let(:native_id) { './spec/generated_spec.rb[1:1]' }
  let(:mapping) do
    [{ check_id:          'vector-check',
       native_rspec_id:   native_id,
       opaque_example_id: Digest::SHA256.hexdigest(Legion::JSON.dump([spec_sha256, native_id])) }]
  end
  let(:input_bytes) { 65_536 }

  around do |example|
    Legion::Settings.with_overlay(codegen: { self_generate: { validation: { run_specs: true } } }) { example.run }
  end

  it 'assesses a genuine correct answer as passing' do
    result = evaluator.evaluate(source: correct_source, prelude: prelude, spec_code: spec_code,
                                mapping: mapping, spec_sha256: spec_sha256, input_bytes: input_bytes)
    expect(result[:assessment_status]).to eq('assessed')
    expect(result[:checks]).to contain_exactly(id: 'vector-check', status: 'passed')
  end

  it 'assesses a genuine wrong answer as a behavioral failure' do
    result = evaluator.evaluate(source: wrong_source, prelude: prelude, spec_code: spec_code,
                                mapping: mapping, spec_sha256: spec_sha256, input_bytes: input_bytes)
    expect(result[:assessment_status]).to eq('assessed')
    expect(result[:checks]).to contain_exactly(id: 'vector-check', status: 'failed')
  end

  it 'rejects a non-expectation exception as unassessed rather than a scored failure' do
    result = evaluator.evaluate(source: exception_source, prelude: prelude, spec_code: spec_code,
                                mapping: mapping, spec_sha256: spec_sha256, input_bytes: input_bytes)
    expect(result[:assessment_status]).to eq('unassessed')
    expect(result[:reason]).to eq('incomplete_native_checks')
    expect(result[:checks]).to be_empty
  end

  it 'includes expectation_failures provenance in native evidence for behavioral failures' do
    execution = client.evaluate_behavior(code: "#{prelude}\n#{wrong_source}", spec_code: spec_code)
    evidence = execution.dig(:stages, :specs, :evidence)

    expect(evidence).to have_key(:expectation_failures)
    expect(evidence[:expectation_failures]).to be_an(Array)
    expect(evidence[:expectation_failures].size).to eq(1)
    expect(evidence[:expectation_failures].first).to match(/\A[a-f0-9]{64}\z/)
    expect(evidence[:evidence_sha256]).to eq(
      Digest::SHA256.hexdigest(Legion::JSON.dump(evidence.except(:evidence_sha256)))
    )
  end

  it 'excludes non-expectation failures from expectation_failures provenance' do
    execution = client.evaluate_behavior(code: "#{prelude}\n#{exception_source}", spec_code: spec_code)
    evidence = execution.dig(:stages, :specs, :evidence)

    expect(evidence).to have_key(:expectation_failures)
    expect(evidence[:expectation_failures]).to eq([])
    expect(evidence[:counts][:failures]).to eq(1)
    expect(evidence[:evidence_sha256]).to eq(
      Digest::SHA256.hexdigest(Legion::JSON.dump(evidence.except(:evidence_sha256)))
    )
  end

  it 'preserves backward compatibility for all-passing evidence without the provenance key' do
    execution = client.evaluate_behavior(code: "#{prelude}\n#{correct_source}", spec_code: spec_code)
    evidence = execution.dig(:stages, :specs, :evidence)

    # Strip the new key to simulate legacy evidence
    legacy = evidence.except(:expectation_failures, :evidence_sha256)
    legacy[:evidence_sha256] = Digest::SHA256.hexdigest(Legion::JSON.dump(legacy))

    result = evaluator.validate_execution(execution: { passed: true, stages: {
                                            syntax: { passed: true }, security: { passed: true },
                                            specs: { passed: true, exit_code: 0, evidence: legacy }
                                          } }, mapping: mapping, spec_sha256: spec_sha256)

    expect(result[:assessment_status]).to eq('assessed')
    expect(result[:checks]).to contain_exactly(id: 'vector-check', status: 'passed')
  end

  it 'rejects legacy evidence that has failures but lacks provenance' do
    execution = client.evaluate_behavior(code: "#{prelude}\n#{wrong_source}", spec_code: spec_code)
    evidence = execution.dig(:stages, :specs, :evidence)

    # Strip the new key to simulate legacy evidence with failures
    legacy = evidence.except(:expectation_failures, :evidence_sha256)
    legacy[:evidence_sha256] = Digest::SHA256.hexdigest(Legion::JSON.dump(legacy))

    result = evaluator.validate_execution(execution: { passed: false, stages: {
                                            syntax: { passed: true }, security: { passed: true },
                                            specs: { passed: false, exit_code: 1, evidence: legacy }
                                          } }, mapping: mapping, spec_sha256: spec_sha256)

    expect(result[:assessment_status]).to eq('unassessed')
    expect(result[:reason]).to eq('incomplete_native_checks')
  end
end
