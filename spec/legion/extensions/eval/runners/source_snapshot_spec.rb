# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'

RSpec.describe Legion::Extensions::Eval::Runners::CodeReview, 'trusted canonical source snapshots' do
  let(:target_path) { 'lib/canonical_fixture/target.rb' }
  let(:context_path) { 'lib/canonical_fixture/context.rb' }
  let(:setup) { 'module CanonicalFixture; SETUP_READY = true; end' }
  let(:context_source) { 'module CanonicalFixture; module Context; def self.value(**) = 3; end; end' }
  let(:code) do
    <<~RUBY
      require 'canonical_fixture/context'
      raise 'setup not ready' unless CanonicalFixture::SETUP_READY
      module CanonicalFixture
        module Target
          @loads = (@loads || 0) + 1
          def self.loads(**) = @loads
          def value(**) = CanonicalFixture::Context.value
        end
      end
    RUBY
  end
  let(:snapshot) do
    { target_path:      target_path.dup,
      readonly_sources: { context_path => { source: context_source.dup, sha256: Digest::SHA256.hexdigest(context_source) } },
      setup:            { source: setup.dup, sha256: Digest::SHA256.hexdigest(setup) } }
  end
  let(:client) { Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new(source_snapshot: snapshot)) }
  let(:suite) do
    <<~RUBY
      require 'canonical_fixture/target'
      module CanonicalFixture
        class Worker
          include CanonicalFixture::Target
        end
      end
      RSpec.describe CanonicalFixture::Worker do
        it 'uses the canonical target exactly once before inclusion' do
          expect(described_class.new.value).to eq(3)
          expect(CanonicalFixture::Target.loads).to eq(1)
          expect(described_class.instance_method(:value).source_location.first).to eq(File.expand_path('lib/canonical_fixture/target.rb'))
          loaded = $LOADED_FEATURES.select { |path| path.end_with?('/canonical_fixture/target.rb') }
          expect(loaded).to eq([File.expand_path('lib/canonical_fixture/target.rb')])
          expect(File.stat('lib/canonical_fixture/context.rb').mode & 0o222).to eq(0)
        end
      end
    RUBY
  end
  let(:validation) { { run_specs: true, llm_review: false, quality_gate: { enabled: false } } }

  around do |example|
    Legion::Settings.with_overlay(codegen: { self_generate: { validation: validation } }) { example.run }
  end

  it 'loads canonical sources once in the native child without changing the controller load path' do
    original_load_path = $LOAD_PATH.dup
    result = client.evaluate_behavior(code: code, spec_code: suite)
    evidence = result.dig(:stages, :specs, :evidence)

    expect(result[:passed]).to be true
    expect($LOAD_PATH).to eq(original_load_path)
    expect(evidence[:pid]).to be_positive
    expect(evidence[:code_sha256]).to eq(Digest::SHA256.hexdigest(code))
    expect(evidence[:source_snapshot]).to include(
      target_path: target_path,
      source_digests: { target_path => Digest::SHA256.hexdigest(code), context_path => Digest::SHA256.hexdigest(context_source) },
      setup_sha256: Digest::SHA256.hexdigest(setup), loader_sha256: match(/\A[0-9a-f]{64}\z/)
    )
    expect(evidence[:source_snapshot].to_s).not_to include(context_source, setup, 'SETUP_READY')
  end

  it 'seeds typed settings before setup only in the canonical worker and binds them to its loader' do
    bootstrap = <<~RUBY
      require 'legion/settings'
      Legion::Settings.get.load_module_settings(extensions: { snapshot_fixture: { enabled: true } })
      raise 'unexpected worker settings' unless Legion::Settings[:extensions][:snapshot_fixture][:enabled] == false
      #{setup}
    RUBY
    snapshot[:setup] = { source: bootstrap, sha256: Digest::SHA256.hexdigest(bootstrap) }
    snapshot[:child_settings] = { extensions: { snapshot_fixture: { enabled: false } } }
    receiver = client
    snapshot[:child_settings][:extensions][:snapshot_fixture][:enabled] = true

    result = receiver.evaluate_behavior(code: code, spec_code: suite)
    expect(result[:passed]).to be true
    identity = result.dig(:stages, :specs, :evidence, :source_snapshot)
    expect(identity[:setup_sha256]).to eq(snapshot[:setup][:sha256])
    expect(Legion::Settings[:extensions][:snapshot_fixture]).to be_nil

    snapshot[:child_settings][:extensions][:snapshot_fixture] = { enabled: false, label: 'second worker' }
    runner = Legion::Extensions::Eval::Helpers::SpecRunner.new(source_snapshot: snapshot)
    changed = Legion::Extensions::Eval::Client.new(spec_runner: runner).evaluate_behavior(code: code, spec_code: suite)
    expect(changed[:passed]).to be true
    other = changed.dig(:stages, :specs, :evidence, :source_snapshot)
    expect(other.except(:loader_sha256)).to eq(identity.except(:loader_sha256))
    expect(other[:loader_sha256]).not_to eq(identity[:loader_sha256])
  end
  it 'propagates parent child-runtime paths into the isolated process environment' do
    original = ENV.to_h
    %w[RUBYLIB LANG LC_ALL BUNDLE_PATH BUNDLE_WITHOUT].each { |key| ENV[key] = "parent-#{key.downcase}" }
    runner = Legion::Extensions::Eval::Helpers::SpecRunner.new
    environment = runner.send(:environment, dir: '/tmp/eval-child')

    expect(environment).to include(
      'RUBYLIB' => 'parent-rubylib', 'LANG' => 'parent-lang', 'LC_ALL' => 'parent-lc_all',
      'BUNDLE_PATH' => 'parent-bundle_path', 'BUNDLE_WITHOUT' => 'parent-bundle_without'
    )
  ensure
    ENV.replace(original) if original
  end

  it 'keeps approved context immutable when caller objects change after construction' do
    receiver = client
    snapshot[:readonly_sources][context_path][:source].replace('# replaced caller data')
    snapshot[:setup][:source].replace('# replaced setup data')
    snapshot[:target_path].replace('lib/replaced.rb')

    expect(receiver.evaluate_behavior(code: code, spec_code: suite)[:passed]).to be true
  end

  it 'supports a canonical target without optional context or setup' do
    runner = Legion::Extensions::Eval::Helpers::SpecRunner.new(source_snapshot: { target_path: 'lib/single_snapshot_fixture.rb' })
    receiver = Legion::Extensions::Eval::Client.new(spec_runner: runner)
    source = 'module SingleSnapshotFixture; def self.value(**) = 11; end'
    spec = "RSpec.describe(SingleSnapshotFixture) { it('uses the target') { expect(described_class.value).to eq(11) } }"
    result = receiver.evaluate_behavior(code: source, spec_code: spec)

    expect(result[:passed]).to be true
    expect(result.dig(:stages, :specs, :evidence, :source_snapshot, :target_path)).to eq('lib/single_snapshot_fixture.rb')
    expect(result.dig(:stages, :specs, :evidence, :source_snapshot, :setup_sha256)).to be_nil
  end

  it 'rejects unapproved shapes, paths, checksums and target collisions before starting a child' do
    expect(Process).not_to receive(:spawn)
    invalid = [snapshot.merge(child_settings: 'false'), snapshot.merge(target_path: '../outside.rb'), snapshot.merge(target_path: '/tmp/outside.rb'),
               snapshot.merge(load_path: '/tmp'), snapshot.merge(readonly_sources: { '../context.rb' => snapshot[:readonly_sources][context_path] }),
               snapshot.merge(readonly_sources: { target_path => snapshot[:readonly_sources][context_path] }),
               snapshot.merge(readonly_sources: { context_path => { source: context_source, sha256: '0' * 64 } }),
               snapshot.merge(setup: { source: setup, sha256: '0' * 64 })]
    invalid.each do |data|
      expect do
        Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new(source_snapshot: data))
      end.to raise_error(ArgumentError)
    end
  end

  it 'does not accept a snapshot or trust grant from runner arguments or an untrusted constructor' do
    expect(Process).not_to receive(:spawn)
    receiver = Legion::Extensions::Eval::Client.new(source_snapshot: snapshot)
    expect(receiver.evaluate_behavior(code: code, spec_code: suite, trusted_specs: true, source_snapshot: snapshot))
      .to eq(passed: false, stages: {}, reason: :spec_operation_required)
  end

  it 'preserves flat mode and ignores snapshot options passed only as runner data' do
    receiver = Legion::Extensions::Eval::Client.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new(evidence: true))
    flat_code = 'module FlatSnapshotFixture; def self.value(**) = 7; end'
    flat_suite = "RSpec.describe(FlatSnapshotFixture) { it('keeps flat mode') { expect(described_class.value).to eq(7) } }"
    result = receiver.evaluate_behavior(code: flat_code, spec_code: flat_suite, source_snapshot: snapshot)

    expect(result[:passed]).to be true
    expect(result.dig(:stages, :specs, :evidence)).not_to have_key(:source_snapshot)
  end

  it 'refuses setup that preloads a staged feature instead of leaving the canonical loader in control' do
    preloading_setup = "#{setup}\nrequire 'canonical_fixture/target'"
    snapshot[:setup] = { source: preloading_setup, sha256: Digest::SHA256.hexdigest(preloading_setup) }
    result = client.evaluate_behavior(code: code, spec_code: suite)

    expect(result[:passed]).to be false
    expect(result.dig(:stages, :specs, :passed)).to be false
    expect(result.dig(:stages, :specs, :evidence, :examples) || []).to be_empty
  end

  it 'withholds evidence when a trusted test changes a private context file after loading it' do
    changed_suite = suite + <<~RUBY
      RSpec.describe('snapshot integrity') do
        it 'mutates only its private fixture file' do
          File.chmod(0o600, 'lib/canonical_fixture/context.rb')
          File.binwrite('lib/canonical_fixture/context.rb', '# changed after require')
        end
      end
    RUBY
    result = client.evaluate_behavior(code: code, spec_code: changed_suite)

    expect(result[:passed]).to be false
    expect(result.dig(:stages, :specs, :errors)).to eq('spec evidence does not match execution')
    expect(result.dig(:stages, :specs)).not_to have_key(:evidence)
  end

  describe 'cross-gem source_root staging' do
    it 'adds source_root lib to the child load path so unstaged siblings resolve' do
      Dir.mktmpdir('cross-gem-root-') do |gem_root|
        lib = File.join(gem_root, 'lib', 'cross_gem_fixture')
        FileUtils.mkdir_p(lib)
        support_code = "module CrossGemFixture; module Support; VALUE = 42; end; end\n"
        File.write(File.join(lib, 'support.rb'), support_code)

        target_code = "require 'cross_gem_fixture/support'\nmodule CrossGemFixture; def self.total(**) = Support::VALUE; end\n"
        cross_snapshot = { target_path: 'lib/cross_gem_fixture/target.rb', source_root: gem_root }
        runner = Legion::Extensions::Eval::Helpers::SpecRunner.new(source_snapshot: cross_snapshot)
        cross_suite = <<~RUBY
          RSpec.describe('cross-gem staging') do
            it('loads the support module from the source root') do
              expect(CrossGemFixture.total).to eq(42)
            end
          end
        RUBY
        result = runner.run(code: target_code, spec_code: cross_suite)
        expect(result[:passed]).to be(true), result.inspect
      end
    end

    it 'includes source_root lib in lib_paths after the staged lib' do
      Dir.mktmpdir('cross-gem-root-') do |gem_root|
        FileUtils.mkdir_p(File.join(gem_root, 'lib'))
        snap = Legion::Extensions::Eval::Helpers::SourceSnapshot.new(
          snapshot: { target_path: 'lib/cross_gem_fixture/target.rb', source_root: gem_root }
        )
        Dir.mktmpdir('staged-') do |staged|
          FileUtils.mkdir_p(File.join(staged, 'lib'))
          paths = snap.lib_paths(dir: staged)
          expect(paths.size).to eq(2)
          expect(paths.first).to end_with('/lib')
          expect(paths.last).to eq(File.realpath(File.join(gem_root, 'lib')))
        end
      end
    end

    it 'returns a single lib path when no source_root is set' do
      snap = Legion::Extensions::Eval::Helpers::SourceSnapshot.new(
        snapshot: { target_path: 'lib/cross_gem_fixture/target.rb' }
      )
      Dir.mktmpdir('staged-') do |staged|
        FileUtils.mkdir_p(File.join(staged, 'lib'))
        paths = snap.lib_paths(dir: staged)
        expect(paths.size).to eq(1)
      end
    end

    it 'rejects an invalid source_root' do
      expect do
        Legion::Extensions::Eval::Helpers::SourceSnapshot.new(
          snapshot: { target_path: 'lib/cross_gem_fixture/target.rb', source_root: '/nonexistent/path' }
        )
      end.to raise_error(ArgumentError)
    end
  end
end
