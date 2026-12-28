# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'

RSpec.describe Legion::Extensions::Eval::Helpers::SpecRunner, 'inert snapshot delivery' do
  let(:target_path) { 'lib/inert_fixture/target.rb' }
  let(:code) do
    <<~RUBY
      module InertFixture
        module Target
          @loads = (@loads || 0) + 1
          def self.loads(**) = @loads
          def self.call(**) = :target_called
        end
      end
    RUBY
  end
  let(:snapshot) do
    { target_path: target_path.dup }
  end

  def runner(snapshot_override: snapshot)
    described_class.for_inert_snapshot(source_snapshot: snapshot_override)
  end

  around do |example|
    Legion::Settings.with_overlay(codegen: { self_generate: { validation: { run_specs: true } } }) { example.run }
  end

  it 'stages canonical bytes without loading or importing the candidate module' do
    suite = <<~RUBY
      RSpec.describe 'inert snapshot isolation' do
        it 'does not auto-load the candidate module' do
          expect(defined?(::InertFixture)).to be_nil
        end

        it 'does not place the snapshot on the load path' do
          snapshot_paths = $LOAD_PATH.select { |p| p.include?('snapshot') }
          expect(snapshot_paths).to be_empty
        end

        it 'provides the candidate bytes at GROWTH_CANDIDATE_A' do
          path = ENV.fetch('GROWTH_CANDIDATE_A')
          expect(File.file?(path)).to be true
          expect(File.binread(path)).to include('InertFixture')
        end

        it 'does not auto-require generated.rb' do
          loaded = $LOADED_FEATURES.select { |f| f.end_with?('/generated.rb') }
          expect(loaded).to be_empty
        end

        it 'does not inherit snapshot paths in RUBYLIB from controller' do
          rubylib = ENV.fetch('RUBYLIB', '')
          snapshot_paths = rubylib.split(File::PATH_SEPARATOR).select { |p| p.include?('snapshot') }
          expect(snapshot_paths).to be_empty
        end
      end
    RUBY

    result = runner.run(code: code, spec_code: suite)
    evidence = result[:evidence]

    expect(result[:passed]).to be true
    expect(result[:exit_code]).to eq(0)
    expect(evidence).to include(candidate_delivery: 'inert_snapshot')
    expect(evidence[:pid]).to be_a(Integer).and be_positive
    expect(evidence[:counts]).to eq(examples: 5, passed: 5, failures: 0, pending: 0, errors: 0)
    expect(evidence[:examples].map { |row| row[:status] }).to all(eq('passed'))
    expect(evidence[:evidence_sha256]).to eq(Digest::SHA256.hexdigest(Legion::JSON.dump(evidence.except(:evidence_sha256))))
  end

  it 'retains the inert delivery marker and digests through failed examples' do
    failing_suite = <<~RUBY
      RSpec.describe 'inert failure retention' do
        it('passes') { expect(true).to be true }
        it('fails deliberately') { expect(false).to be true }
      end
    RUBY

    result = runner.run(code: code, spec_code: failing_suite)
    evidence = result[:evidence]

    expect(result[:passed]).to be false
    expect(evidence).to include(candidate_delivery: 'inert_snapshot')
    expect(evidence[:counts]).to eq(examples: 2, passed: 1, failures: 1, pending: 0, errors: 0)
    expect(evidence[:evidence_sha256]).to eq(Digest::SHA256.hexdigest(Legion::JSON.dump(evidence.except(:evidence_sha256))))
  end

  it 'detects when staged bytes are changed during execution' do
    tamper_suite = <<~RUBY
      RSpec.describe 'staged byte tampering' do
        it 'changes the staged candidate' do
          path = ENV.fetch('GROWTH_CANDIDATE_A')
          File.write(path, 'TAMPERED')
          expect(true).to be true
        end
      end
    RUBY

    result = runner.run(code: code, spec_code: tamper_suite)

    # Either the write fails (readonly 0o400) or digests mismatch
    expect(result[:passed]).to be false
  end

  it 'rejects malformed snapshot input' do
    expect { runner(snapshot_override: { target_path: '../../../escape.rb' }) }.to raise_error(ArgumentError)
    expect { runner(snapshot_override: { target_path: 123 }) }.to raise_error(ArgumentError)
    expect { runner(snapshot_override: {}) }.to raise_error(ArgumentError)
  end

  it 'rejects code with null bytes' do
    result = runner.run(code: "module X; end\x00", spec_code: 'RSpec.describe("x") { it("y") { } }')
    expect(result).to include(passed: false, errors: 'invalid snapshot input')
  end

  it 'does not leak candidate_delivery through ordinary constructor kwargs' do
    ordinary = described_class.new(evidence: true, candidate_delivery: 'inert_snapshot')
    plain_code = 'module PlainFixture; def self.call(**) = :ok; end'
    suite = <<~RUBY
      RSpec.describe 'plain delivery' do
        it('runs') { expect(PlainFixture.call).to eq(:ok) }
      end
    RUBY

    result = ordinary.run(code: plain_code, spec_code: suite)
    expect(result.dig(:evidence, :candidate_delivery)).to be_nil
  end

  context 'with readonly_sources' do
    let(:context_path) { 'lib/inert_fixture/context.rb' }
    let(:context_source) { 'module InertFixture; module Context; VALUE = 42; end; end' }
    let(:snapshot_with_sources) do
      { target_path:      target_path.dup,
        readonly_sources: { context_path => { source: context_source, sha256: Digest::SHA256.hexdigest(context_source) } } }
    end

    it 'stages readonly sources without placing them on the load path' do
      suite = <<~RUBY
        RSpec.describe 'readonly source isolation' do
          it 'does not auto-load readonly sources' do
            expect(defined?(::InertFixture::Context)).to be_nil
          end

          it 'makes the candidate bytes readable' do
            path = ENV.fetch('GROWTH_CANDIDATE_A')
            expect(File.binread(path)).to include('InertFixture')
          end
        end
      RUBY

      result = runner(snapshot_override: snapshot_with_sources).run(code: code, spec_code: suite)
      evidence = result[:evidence]

      expect(result[:passed]).to be true
      expect(evidence).to include(candidate_delivery: 'inert_snapshot')
      expect(evidence[:source_snapshot]).to be_a(Hash)
      expect(evidence[:source_snapshot][:source_digests]).to have_key(context_path)
    end
  end
end
