# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Eval::Runners::CodeReview, 'supplied specs' do
  let(:client) { Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new) }
  let(:validation) { { run_specs: true, llm_review: false, quality_gate: { enabled: false } } }
  let(:limits) { {} }
  let(:code) { 'module ArithmeticFixture; def self.double(number) = number * 2; end' }
  let(:suite) do
    <<~RUBY
      RSpec.describe ArithmeticFixture do
        it 'doubles the supplied value' do
          expect(described_class.double(4)).to eq(8)
          expect(ENV['EVAL_PARENT_ONLY']).to be_nil
        end
      end
    RUBY
  end
  let(:request) { { code: code, spec_code: suite, generation_id: 'fixture' } }

  around do |example|
    Legion::Settings.with_overlay(codegen: { self_generate: { validation: validation } }, extensions: { eval: { review: limits } }) do
      example.run
    end
  end

  it 'runs the full local fixture in isolation and keeps the review contract' do
    previous = ENV.fetch('EVAL_PARENT_ONLY', nil)
    ENV['EVAL_PARENT_ONLY'] = 'fixture'
    result = client.review_generated(**request)
    expect(result).to include(passed: true, verdict: 'approve', code: code, spec_code: suite, generation_id: 'fixture')
    expect(result.dig(:stages, :specs)).to include(passed: true, output: a_string_including('1 example, 0 failures'), errors: '', exit_code: 0)
  ensure
    ENV['EVAL_PARENT_ONLY'] = previous
  end

  it 'does not accept trust from a runner payload, a default client or a truthy string' do
    expect(Process).not_to receive(:spawn)
    [described_class, Legion::Extensions::Eval::Client.new, Legion::Extensions::Eval::Client.new(trusted_specs: 'true')].each do |receiver|
      result = receiver.review_generated(**request, trusted_specs: true, source: :local, context: { trusted_specs: true })
      expect(result).to include(passed: false, verdict: 'revise')
      expect(result.dig(:stages, :specs)).to include(passed: false, errors: a_string_including('allowed spec operation'), exit_code: -1)
    end
  end

  it 'leaves the nil spec path used by Mind Growth independent of the local runner' do
    expect(Process).not_to receive(:spawn)
    result = described_class.review_generated(**request, spec_code: nil, context: { source: :mind_growth })
    expect(result).to include(passed: true, verdict: 'approve', spec_code: nil)
    expect(result[:stages].keys).to contain_exactly(:syntax, :security)
  end

  it 'does not launch even a trusted suite when the host switch is off' do
    validation[:run_specs] = false
    expect(Process).not_to receive(:spawn)
    expect(client.review_generated(**request)[:stages]).not_to have_key(:specs)
  end

  it 'does not interpret request metadata or malformed inputs as permission to run' do
    expect(Process).not_to receive(:spawn)
    expect(client.review_generated(**request, spec_code: {})).to include(passed: false)
    expect(client.review_generated(**request, code: ' ')).to include(passed: false)
    validation[:run_specs] = 'false'
    expect(client.review_generated(**request, run_specs: true)).to include(passed: false, verdict: 'revise')
  end

  it 'stops before model review and scoring when a supplied example fails' do
    validation[:llm_review] = true
    validation[:quality_gate] = { enabled: true, threshold: 0.0 }
    gate = stub_const('Legion::Extensions::Factory::Helpers::QualityGate', Module.new { def self.score(**); end })
    expect(gate).not_to receive(:score)
    expect(Legion::Extensions::Eval::Runners::AgenticReview).not_to receive(:review_output)
    result = client.review_generated(**request, spec_code: suite.sub('eq(8)', 'eq(7)'))
    expect(result).to include(passed: false, verdict: 'revise')
    expect(result[:stages]).not_to have_key(:quality_gate)
    expect(result.dig(:stages, :specs)).to include(passed: false, exit_code: 1, output: a_string_including('1 failure'))
  end

  it 'does not credit a blank, empty or pending-only suite' do
    ['', '  ', '# no examples', "RSpec.describe(ArithmeticFixture) { it 'unfinished' }"].each do |spec|
      result = client.review_generated(**request, spec_code: spec)
      expect(result).to include(passed: false, verdict: 'revise')
      expect(result.dig(:stages, :specs)).to include(passed: false, errors: a_string_matching(/nonempty|no example/))
    end
  end

  it 'accepts a passing example alongside a pending example' do
    spec = "#{suite}RSpec.describe(ArithmeticFixture) { it 'unfinished' }"
    result = client.review_generated(**request, spec_code: spec)
    expect(result.dig(:stages, :specs)).to include(passed: true, exit_code: 0, output: a_string_including('1 pending'))
  end

  it 'requires a real report even if the test process exits successfully before running examples' do
    result = client.review_generated(**request, spec_code: 'exit(0)')
    expect(result).to include(passed: false, verdict: 'revise')
    expect(result.dig(:stages, :specs)).to include(passed: false, exit_code: 0)
  end

  it 'requests revision if the launcher is unavailable' do
    allow(Process).to receive(:spawn).and_raise(Errno::ENOENT)
    expect(client.review_generated(**request)).to include(passed: false, verdict: 'revise')
  end

  it 'rejects invalid limits before starting a child' do
    limits[:spec_timeout_seconds] = 0
    expect(Process).not_to receive(:spawn)
    expect(client.review_generated(**request)).to include(passed: false, verdict: 'revise')
  end

  it 'terminates the private process group and reaps the child when the deadline expires' do
    limits[:spec_timeout_seconds] = 1
    pid = nil
    allow(Process).to receive(:spawn).and_wrap_original do |original, *args, **options|
      pid = original.call(*args, **options)
    end
    allow(Process).to receive(:kill).and_call_original
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = client.review_generated(**request, spec_code: "RSpec.describe(ArithmeticFixture) { it('waits') { sleep 15 } }")
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 6
    expect(result).to include(passed: false, verdict: 'revise')
    expect(result.dig(:stages, :specs)).to include(passed: false, exit_code: -1, errors: a_string_including('timed out'))
    expect(Process).to have_received(:kill).with('KILL', -pid)
    expect { Process.waitpid(pid, Process::WNOHANG) }.to raise_error(Errno::ECHILD)
  end
end
