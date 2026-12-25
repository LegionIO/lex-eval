# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'

RSpec.describe Legion::Extensions::Eval::Helpers::SpecRunner, 'batch source delivery' do
  let(:code) { 'module BatchDeliveryFixture; def self.call(value:) = value; end' }
  let(:suite) do
    <<~RUBY
      RSpec.describe 'approved batch source delivery' do
        it('receives exact inert source bytes') { expect(File.binread('generated.rb')).to eq(#{code.dump}) }
        it('does not load the candidate in the grading process') { expect(defined?(::BatchDeliveryFixture)).to be_nil }
      end
    RUBY
  end

  around do |example|
    Legion::Settings.with_overlay(codegen: { self_generate: { validation: { run_specs: true } } }) { example.run }
  end

  def client(runner:)
    Legion::Extensions::Eval::Client.new(spec_runner: runner)
  end

  it 'delivers bytes to the actual native verifier without auto-requiring the candidate' do
    expect(Legion::Extensions::Eval::Runners::AgenticReview).not_to receive(:review_output)
    result = client(runner: described_class.for_batch_verifier).evaluate_behavior(code: code, spec_code: suite)
    evidence = result.dig(:stages, :specs, :evidence)

    expect(result[:passed]).to be true
    expect(evidence).to include(candidate_delivery: 'inert_file', code_sha256: Digest::SHA256.hexdigest(code),
                                spec_sha256: Digest::SHA256.hexdigest(suite), exit_code: 0,
                                counts: { examples: 2, passed: 2, failures: 0, pending: 0, errors: 0 })
    expect(evidence[:pid]).to be_positive
    expect(evidence[:examples].map { |row| row[:status] }).to eq(%w[passed passed])
    expect(evidence[:evidence_sha256]).to eq(Digest::SHA256.hexdigest(Legion::JSON.dump(evidence.except(:evidence_sha256))))
    expect(result.keys & %i[approved adopted activated]).to eq([])
  end

  it 'keeps ordinary source loading and ignores delivery claims in constructor or runner payloads' do
    runner = described_class.new(evidence: true, batch_verifier: true, candidate_delivery: 'inert_file')
    result = client(runner: runner).evaluate_behavior(code: code, spec_code: suite, batch_verifier: true, candidate_delivery: 'inert_file')

    expect(result[:passed]).to be false
    expect(result.dig(:stages, :specs, :evidence, :counts)).to include(examples: 2, passed: 1, failures: 1)
    expect(result.dig(:stages, :specs, :evidence)).not_to have_key(:candidate_delivery)
  end

  it 'retains failed independent native checks in the inert delivery operation' do
    failing_suite = suite.sub('to be_nil', 'to be(true)')
    result = client(runner: described_class.for_batch_verifier).evaluate_behavior(code: code, spec_code: failing_suite)

    expect(result[:passed]).to be false
    expect(result.dig(:stages, :specs, :evidence)).to include(candidate_delivery: 'inert_file', exit_code: 1,
                                                              counts: { examples: 2, passed: 1, failures: 1, pending: 0, errors: 0 })
  end
end
