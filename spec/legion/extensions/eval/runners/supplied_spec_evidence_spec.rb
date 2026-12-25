# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'

RSpec.describe Legion::Extensions::Eval::Runners::CodeReview, 'trusted spec evidence' do
  let(:client) { Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new(evidence: true)) }
  let(:code) { 'module EvidenceFixture; def self.value = 12; end' }
  let(:suite) do
    <<~RUBY
      RSpec.describe EvidenceFixture do
        it('private requirement description') { expect(described_class.value).to eq(12) }
      end
    RUBY
  end
  let(:validation) { { run_specs: true, llm_review: false, quality_gate: { enabled: false } } }

  around do |example|
    Legion::Settings.with_overlay(codegen: { self_generate: { validation: validation } }) { example.run }
  end

  it 'binds sanitized example statuses to the actual execution, source, suite and native report' do
    pid = nil
    report_bytes = nil
    allow(Process).to receive(:spawn).and_wrap_original do |original, *args, **options|
      pid = original.call(*args, **options)
    end
    allow(File).to receive(:binread).and_wrap_original do |original, *args|
      bytes = original.call(*args)
      report_bytes = bytes if args.first.end_with?('/tmp/rspec_results.json')
      bytes
    end

    result = client.review_generated(code: code, spec_code: suite)
    evidence = result.dig(:stages, :specs, :evidence)
    expect(result.dig(:stages, :specs, :passed)).to be true
    expect(evidence).to include(
      pid: pid, exit_code: 0, code_sha256: Digest::SHA256.hexdigest(code), spec_sha256: Digest::SHA256.hexdigest(suite),
      report_sha256: Digest::SHA256.hexdigest(report_bytes),
      counts: { examples: 1, passed: 1, failures: 0, pending: 0, errors: 0 }
    )
    expect(evidence[:examples]).to contain_exactly(id: match(/\A[0-9a-f]{64}\z/), status: 'passed')
    expect(evidence[:evidence_sha256]).to eq(Digest::SHA256.hexdigest(Legion::JSON.dump(evidence.except(:evidence_sha256))))
    expect(evidence.to_s).not_to include('private requirement description', 'EvidenceFixture', 'generated_spec.rb')
  end

  it 'preserves failed native outcomes without exporting descriptions, exceptions or expected values' do
    failed_suite = suite.sub('eq(12)', "eq('private expected value')")
    result = client.review_generated(code: code, spec_code: failed_suite)
    evidence = result.dig(:stages, :specs, :evidence)

    expect(result.dig(:stages, :specs)).to include(passed: false, exit_code: 1)
    expect(evidence[:counts]).to eq(examples: 1, passed: 0, failures: 1, pending: 0, errors: 0)
    expect(evidence[:examples]).to contain_exactly(id: match(/\A[0-9a-f]{64}\z/), status: 'failed')
    expect(evidence.to_s).not_to include('private expected value', 'private requirement description', 'exception', 'backtrace')
  end

  it 'keeps the same opaque check identity across actual source variants on the same frozen suite' do
    passing = client.review_generated(code: code, spec_code: suite).dig(:stages, :specs, :evidence)
    failing = client.review_generated(code: code.sub('= 12', '= 13'), spec_code: suite).dig(:stages, :specs, :evidence)

    expect(passing[:examples].map { |row| row[:id] }).to eq(failing[:examples].map { |row| row[:id] })
    expect(passing[:examples].map { |row| row[:status] }).to eq(['passed'])
    expect(failing[:examples].map { |row| row[:status] }).to eq(['failed'])
    expect(passing[:code_sha256]).not_to eq(failing[:code_sha256])
    expect(passing[:pid]).not_to eq(failing[:pid])
  end

  it 'retains pending statuses without changing the existing mixed-suite pass rule' do
    mixed_suite = "#{suite}RSpec.describe(EvidenceFixture) { it('private pending requirement') }"
    result = client.review_generated(code: code, spec_code: mixed_suite)

    expect(result.dig(:stages, :specs, :passed)).to be true
    expect(result.dig(:stages, :specs, :evidence, :counts)).to eq(examples: 2, passed: 1, failures: 0, pending: 1, errors: 0)
    expect(result.dig(:stages, :specs, :evidence, :examples).map { |row| row[:status] }).to contain_exactly('passed', 'pending')
  end

  it 'keeps evidence off by default and ignores runner-payload or string opt-ins' do
    clients = [Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new),
               Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new, spec_evidence: 'true')]
    clients.each do |receiver|
      result = receiver.review_generated(code: code, spec_code: suite, spec_evidence: true)
      expect(result.dig(:stages, :specs)).to include(passed: true)
      expect(result.dig(:stages, :specs).keys).to contain_exactly(:passed, :output, :errors, :exit_code)
    end
  end

  context 'when a native report is inconsistent' do
    let(:runner) { Legion::Extensions::Eval::Helpers::SpecRunner.new(evidence: true) }
    let(:status) { instance_double(Process::Status, exitstatus: 0, success?: true, pid: 42) }
    let(:report) do
      { summary: { example_count: 1, failure_count: 0, pending_count: 0, errors_outside_of_examples_count: 0 },
        summary_line: '1 example, 0 failures', examples: [{ id: './spec/generated_spec.rb[1:1]', status: 'passed' }] }
    end

    before do
      allow(runner).to receive(:execute) do |dir:, **|
        File.write(File.join(dir, 'tmp', 'rspec_results.json'), Legion::JSON.dump(report))
        status
      end
    end

    it 'withholds evidence when row statuses do not match native counts' do
      report[:examples].first[:status] = 'failed'
      result = runner.run(code: code, spec_code: suite)
      expect(result).to include(passed: false)
      expect(result).not_to have_key(:evidence)
    end

    it 'withholds evidence when native example identities are duplicated' do
      report[:summary][:example_count] = 2
      report[:examples] *= 2
      result = runner.run(code: code, spec_code: suite)
      expect(result).to include(passed: false)
      expect(result).not_to have_key(:evidence)
    end

    it 'withholds evidence if the executed source changed during the run' do
      allow(runner).to receive(:execute) do |dir:, **|
        File.write(File.join(dir, 'generated.rb'), '# replaced during execution')
        File.write(File.join(dir, 'tmp', 'rspec_results.json'), Legion::JSON.dump(report))
        status
      end
      result = runner.run(code: code, spec_code: suite)
      expect(result).to include(passed: false)
      expect(result).not_to have_key(:evidence)
    end
  end
end
