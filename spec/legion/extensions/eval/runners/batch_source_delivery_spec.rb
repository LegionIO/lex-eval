# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'
require 'tmpdir'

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
  let(:sealed_payload) { '{"expected":"trusted-value","secret":"do-not-report"}' }

  let(:sealed_data) do
    path = File.join(@sealed_root, 'input.json')
    File.binwrite(path, sealed_payload)
    { path: File.realpath(path), sha256: Digest::SHA256.hexdigest(sealed_payload) }
  end

  let(:sealed_suite) do
    <<~RUBY
      RSpec.describe 'sealed batch input' do
        it('receives exact trusted input bytes') { expect(File.binread('tmp/transfer-data.json')).to eq(#{sealed_payload.dump}) }
        it('does not load the candidate in the grading process') { expect(defined?(::BatchDeliveryFixture)).to be_nil }
      end
    RUBY
  end

  def sealed_runner
    described_class.for_batch_verifier(sealed_data: sealed_data)
  end

  around do |example|
    Dir.mktmpdir('lex-eval-sealed') do |root|
      @sealed_root = root
      example.run
    end
  end

  it 'delivers exact pinned bytes to trusted checks without loading the candidate or leaking data' do
    result = sealed_runner.run(code: "raise 'candidate must remain inert'", spec_code: sealed_suite)

    expect(result[:passed]).to be true
    expect(result[:output]).not_to include(sealed_payload, sealed_data[:path], sealed_data[:sha256])
    expect(result[:errors]).not_to include(sealed_payload, sealed_data[:path], sealed_data[:sha256])
  end

  it 'rejects a missing or mismatched pin before starting the suite' do
    expect(Process).not_to receive(:spawn)

    missing = described_class.for_batch_verifier(sealed_data: sealed_data.merge(path: File.join(@sealed_root, 'missing.json')))
                             .run(code: code, spec_code: "raise 'suite must not run'")
    malformed = described_class.for_batch_verifier(sealed_data: { path: sealed_data[:path] })
                               .run(code: code, spec_code: "raise 'suite must not run'")
    wrong = described_class.for_batch_verifier(sealed_data: sealed_data.merge(sha256: '0' * 64))
                           .run(code: code, spec_code: "raise 'suite must not run'")

    [missing, malformed, wrong].each do |result|
      expect(result).to include(passed: false, exit_code: -1, output: '')
      expect(result[:errors]).not_to include(sealed_data[:path], sealed_data[:sha256], sealed_payload)
    end
  end

  it 'fails if the pinned source drifts during verification' do
    drift = '{"expected":"changed"}'
    drift_suite = <<~RUBY
      RSpec.describe 'drift' do
        it 'changes the host input after staging' do
          File.binwrite(#{sealed_data[:path].dump}, #{drift.dump})
          expect(true).to be(true)
        end
      end
    RUBY

    result = sealed_runner.run(code: "raise 'candidate must remain inert'", spec_code: drift_suite)

    expect(result[:errors]).not_to include(sealed_data[:path], sealed_data[:sha256], sealed_payload)
    expect(result).to include(passed: false, exit_code: -1, output: '')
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
