# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Eval::Client, '#compare_fixtures' do
  let(:timer) do
    <<~RUBY
      RSpec.describe Example::Timer do
        it 'defaults to false' do
          actor = described_class.new
          expect(actor.enabled?).to be false
        end
      end
    RUBY
  end
  let(:settings) do
    <<~RUBY
      RSpec.describe 'fixture' do
        context 'with a directory' do
          let(:agents_dir) { 'test' }
          before { allow(Legion::Settings).to receive(:dig).with(:agents, :directory).and_return(agents_dir) }
          it('reads') { expect(read).to eq('test') }
        end
      end
    RUBY
  end
  let(:original) { { 'spec/timer_spec.rb' => timer, 'spec/settings_spec.rb' => settings } }
  let(:corrected) do
    isolated = settings.sub(/before \{.+\}/, 'around { |e| Legion::Settings.with_overlay(agents: { directory: agents_dir }) { e.run } }')
    { 'spec/timer_spec.rb' => timer.sub('described_class.new', 'described_class.allocate'), 'spec/settings_spec.rb' => isolated }
  end

  def compare(candidate:, reference: corrected)
    described_class.new.compare_fixtures(before: original, candidate: candidate, reference: reference)
  end

  it 'recognizes a single independent timer or directory failure without weakening the positive control' do
    { 'spec/timer_spec.rb' => :inert_actors, 'spec/settings_spec.rb' => :isolated_settings }.each do |path, criterion|
      before = original.slice(path)
      repaired = corrected.slice(path)
      client = described_class.new
      report = client.compare_fixtures(before: before, candidate: repaired, reference: repaired)
      expect(report).to include(method: 'static_fixture_checks', success: true, status: :passed, verified: true, executed: false)
      expect(report.dig(:before, :checks).reject { |_, result| result }.keys).to eq([criterion])
      expect(client.compare_fixtures(before: before, candidate: before, reference: repaired)).to include(status: :failed)
      expect(client.compare_fixtures(before: before, candidate: repaired, reference: before)).to include(status: :unassessed, reason: :invalid_reference)
      expect(client.compare_fixtures(before: repaired, candidate: repaired, reference: repaired)).to include(status: :unassessed, reason: :invalid_baseline)
    end
  end

  context 'with independent directory measurements from a local operator' do
    let(:readings) do
      [{ host_version: '1.9.68', configured_directory: nil, default_definition_count: 0, observed_count: 0 },
       { host_version: '1.9.68', configured_directory: nil, default_definition_count: 1, observed_count: 1 }]
    end
    let(:client) { described_class.new(fixture_measurements: readings) }
    let(:path) { 'spec/settings_spec.rb' }
    let(:absent) do
      <<~RUBY
        RSpec.describe 'when no directory exists' do
          before { allow(Legion::Settings).to receive(:dig).with(:agents, :directory).and_return(nil) }
          it('loads no definitions') { expect(Legion::Extensions.load_yaml_agents).to eq([]) }
        end
      RUBY
    end
    let(:inputs) do
      delegated = absent.sub('  before', "  before { allow(Legion::Settings).to receive(:dig).and_call_original }\n  before")
      explicit = absent.sub(/before \{.+\}/, 'before { allow(Legion::Extensions).to receive(:default_agents_directory).and_return(nil) }')
      { before: original.merge(path => absent), candidate: corrected.merge(path => delegated), reference: corrected.merge(path => explicit) }
    end

    it 'attaches only the measured host discrepancy without changing the static verdict' do
      control = described_class.new.compare_fixtures(**inputs, fixture_measurements: readings)
      report = client.compare_fixtures(**inputs)
      expect(control).not_to have_key(:counterexample)
      expect(report.except(:counterexample)).to eq(control)
      expect(report).to include(success: false, status: :failed, verified: true, executed: false)
      expect(report[:counterexample]).to eq(
        criterion: 'isolated_settings', control: 'missing_agents_default_present',
        observed_input: { configured_directory: nil, default_definition_count: 1 },
        baseline_count: 0, expected_count: 0, observed_count: 1, measured: true,
        source: 'trusted_host_control', evidence_id: 'legionio:1.9.68:missing_agents_default_present:v1'
      )
    end

    it 'rejects partial, inconsistent, untyped or annotated readings' do
      first, last = readings
      invalid = [nil, {}, [first], readings.reverse, [first, last, last], [first, nil],
                 [first, last.merge(host_version: '1.9.69')], [first, last.merge(observed_count: 0)],
                 [first, last.merge(observed_count: 1.0)], [first, last.merge(configured_directory: 'other')],
                 [first, last.merge(prompt: 'untrusted')], readings.map { |entry| entry.merge(host_version: 'free text') }]
      invalid.each do |pair|
        report = described_class.new(fixture_measurements: pair).compare_fixtures(**inputs)
        expect(report).not_to have_key(:counterexample)
        expect(report).to include(success: false, status: :failed, executed: false)
      end
    end

    it 'requires the same active loader assertion and exactly one isolated failure' do
      expect(client.compare_fixtures(**inputs, reference: nil)).not_to have_key(:counterexample)
      expect(client.compare_fixtures(**inputs, candidate: inputs[:before])).not_to have_key(:counterexample)
      expect(client.compare_fixtures(**inputs, candidate: inputs[:reference])).not_to have_key(:counterexample)
      other = inputs.transform_values { |files| files.merge(path => files[path].sub('Legion::Extensions.load_yaml_agents', 'other_read')) }
      report = client.compare_fixtures(**other)
      expect(report).to include(success: false, status: :failed, verified: true)
      expect(report).not_to have_key(:counterexample)
    end
  end

  it 'detects the known failure and grades the candidate without executing proposed source' do
    source = corrected.fetch('spec/timer_spec.rb')
    proposal = corrected.merge('spec/timer_spec.rb' => "raise 'inert source'\n#{source}")
    report = compare(candidate: proposal)
    expect(report).to include(success: false, status: :failed, verified: true, executed: false, method: 'static_fixture_checks')
    expect(report.dig(:before, :checks)).to include(inert_actors: false, isolated_settings: false)
    expect(report.dig(:reference, :passed)).to be(true)
    expect(report.dig(:candidate, :passed)).to be(false)
    expect(report.dig(:candidate, :source_digests)).not_to eq(report.dig(:reference, :source_digests))
  end

  it 'uses the same invariants for an independently written setting isolation' do
    fallback = 'before { allow(Legion::Settings).to receive(:dig).and_call_original }'
    alternate = settings.sub('context', "#{fallback}\n context")
    report = compare(candidate: corrected.merge('spec/settings_spec.rb' => alternate))
    expect(report).to include(success: true, status: :passed, verified: true, executed: false)
    expect(report.dig(:candidate, :passed)).to be(true)
    wrong_scope = settings.sub('context', "context('elsewhere') { #{fallback} }\n context")
    expect(compare(candidate: corrected.merge('spec/settings_spec.rb' => wrong_scope)).dig(:candidate, :checks, :isolated_settings)).to be(false)
  end

  it 'withholds judgment when another settings stub follows the directory binding' do
    scope = 'spec/settings_spec.rb'
    fallback = 'before { allow(Legion::Settings).to receive(:dig).and_call_original }'
    ordered = settings.sub('  context', "  #{fallback}\n  context")
    repeated = ordered.sub('    it', "    #{fallback}\n    it")
    expect(compare(candidate: corrected.merge(scope => ordered))).to include(success: true)
    proposal = corrected.merge(scope => repeated)
    result = compare(candidate: proposal)
    expect(result).to include(success: false, status: :unassessed, reason: :invalid_measurement, verified: true, executed: false)
    expect(result[:candidate]).to include(passed: false, status: :unassessed)
    expect(compare(candidate: corrected, reference: proposal)).to include(success: false, status: :unassessed, verified: false)
  end

  it 'rejects unchanged actors, removed expectations, disabled examples, broken syntax and unrelated paths' do
    fixed = corrected.fetch('spec/timer_spec.rb')
    invalid = [timer, fixed.sub('expect(actor.enabled?).to be false', 'true'), fixed.sub('it ', 'xit '), "if false\n#{fixed}\nend", 'def missing(']
    invalid.each do |text|
      expect(compare(candidate: corrected.merge('spec/timer_spec.rb' => text)).dig(:candidate, :passed)).to be(false)
    end
    expect(compare(candidate: corrected.merge('unrelated.rb' => 'true')).dig(:candidate, :checks, :scope)).to be(false)
  end

  it 'accepts a scoped inert timer factory while rejecting incomplete or unrelated setup' do
    stub = 'before { allow(Concurrent::TimerTask).to receive(:new).and_return(double(execute: nil, shutdown: nil)) }'
    source = timer.sub('  it ', "  #{stub}\n  it ")
    report = compare(candidate: corrected.merge('spec/timer_spec.rb' => source))
    expect(report).to include(success: true, status: :passed, verified: true, executed: false)
    [source.sub('execute: nil', 'execute: launch'), source.sub('shutdown: nil', 'other: nil'),
     source.sub('before', 'after'), "#{stub}\n#{timer}"].each do |text|
      invalid = compare(candidate: corrected.merge('spec/timer_spec.rb' => text))
      expect(invalid).to include(success: false, status: :failed)
      expect(invalid.dig(:candidate, :checks, :inert_actors)).to be(false)
    end
  end

  it 'can distinguish a delegated settings read from an isolated missing directory' do
    scope = 'spec/settings_spec.rb'
    delegate = <<~RUBY
      before do
        preserved = Legion::Settings.method(:dig)
        allow(Legion::Settings).to receive(:dig) do |*keys|
          keys == [:agents, :directory] ? agents_dir : preserved.call(*keys)
        end
      end
    RUBY
    alternate = settings.sub(/before \{.+\}/, delegate)
    expect(compare(candidate: corrected.merge(scope => alternate))).to include(success: true, status: :passed)
    lost = alternate.sub('preserved.call(*keys)', 'nil')
    expect(compare(candidate: corrected.merge(scope => lost)).dig(:candidate, :checks, :isolated_settings)).to be(false)
    [alternate.gsub('preserved', 'agents_dir'), alternate.gsub('keys', 'agents_dir')].each do |shadowed|
      report = compare(candidate: corrected.merge(scope => shadowed))
      expect(report).to include(success: false, status: :failed)
      expect(report.dig(:candidate, :checks, :isolated_settings)).to be(false)
    end

    before = original.merge(scope => settings.sub('and_return(agents_dir)', 'and_return(nil)'))
    ambient = corrected.merge(scope => alternate.sub('? agents_dir :', '? nil :'))
    explicit = settings.sub(/before \{.+\}/, 'before { allow(Legion::Extensions).to receive(:default_agents_directory).and_return(nil) }')
    reference = corrected.merge(scope => explicit)
    report = described_class.new.compare_fixtures(before: before, candidate: ambient, reference: reference)
    expect(report).to include(success: false, status: :failed, verified: true, executed: false)
    expect(report.dig(:candidate, :checks)).to include(examples_preserved: true, inert_actors: true, isolated_settings: false)
  end

  it 'never awards credit when the control itself suppresses the original examples' do
    broken = corrected.transform_values { |text| text.sub('  it', "  around { |_example| nil }\n  it") }
    expect(compare(candidate: corrected, reference: broken)).to include(success: false, status: :unassessed, verified: false)
  end

  it 'does not establish an independent control if the original case or reference is invalid' do
    [nil, {}, original].each do |reference|
      report = compare(candidate: corrected, reference: reference)
      expect(report).to include(success: false, status: :unassessed, verified: false, executed: false)
      expect(report[:candidate]).to include(passed: false, status: :unassessed)
    end
    expect(described_class.new.compare_fixtures(before: {}, candidate: {}, reference: {})).to include(success: false, status: :unassessed)
  end

  it 'does not mark a missing proposal as a measured failure or a success' do
    [nil, {}, { 'spec/timer_spec.rb' => nil }].each do |candidate|
      report = compare(candidate: candidate)
      expect(report).to include(success: false, status: :unassessed, verified: true, executed: false)
      expect(report[:candidate]).to include(passed: false, status: :unassessed)
    end
  end

  it 'leaves incompatible path encodings and binary sources unassessed' do
    [corrected.transform_keys { |path| path.encode(Encoding::UTF_16LE) }, corrected.transform_values { |text| "#{text}\0" }].each do |candidate|
      expect(compare(candidate: candidate)).to include(success: false, status: :unassessed, verified: true, executed: false)
    end
  end

  it 'retains the original groups, receivers, settings values and setup around each assertion' do
    file = 'spec/settings_spec.rb'
    fixed = corrected.fetch(file)
    mutations = [
      fixed.sub('directory: agents_dir', 'directory: nil'),
      fixed.sub('|e|', '|agents_dir|').sub('e.run', 'agents_dir.run'),
      fixed.sub("let(:agents_dir) { 'test' }", ''),
      fixed.sub("let(:agents_dir) { 'test' }", "let(:agents_dir) { 'other' }"),
      fixed.sub("context 'with a directory'", "context 'with a directory', if: false"),
      fixed.sub('e.run', 'e.run if false'),
      fixed.sub('e.run', 'nil'),
      fixed.sub('it(', "around { |_example| nil }\n it("),
      fixed.sub('expect(read)', 'expect(true)'),
      fixed.sub('to eq(\'test\')', 'to be_a(String)')
    ]
    mutations.each do |text|
      expect(text).not_to eq(fixed)
      report = compare(candidate: corrected.merge(file => text))
      expect(report).to include(success: false, status: :failed, verified: true, executed: false)
      expect(report.dig(:candidate, :passed)).to be(false)
    end
  end
end
