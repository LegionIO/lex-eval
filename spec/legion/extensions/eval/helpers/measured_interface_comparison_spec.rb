# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/helpers/measured_interface_comparison'

RSpec.describe Legion::Extensions::Eval::Helpers::MeasuredInterfaceComparison do
  let(:owner) do
    stub_const('ObservedCounter', Class.new do
      def bytes(text) = text.bytesize
      def characters(text) = text.length
      def graphemes(text) = text.grapheme_clusters.size
      def fallback(text) = text.size
      def unobserved(text) = raise("unexpected invocation #{text}")
    end)
  end
  let(:declarations) do
    <<~RUBY
      class ObservedCounter
        def bytes(text)
        end
        def characters(text)
        end
        def graphemes(text)
        end
        def fallback(text)
        end
        def unobserved(text)
        end
      end
    RUBY
  end
  let(:probe) { "e\u0301" }
  let(:source) { "def count(counter, value)\n  counter.bytes(value)\nend\n" }
  let(:before) { { 'counter.rb' => source, 'context.rb' => declarations } }
  let(:site) { { path: 'counter.rb', line: 2, receiver: :counter, method: owner.public_instance_method(:graphemes) } }
  let(:readings) do
    %i[bytes characters graphemes fallback].to_h do |name|
      member = owner.public_instance_method(name)
      [member, { units: member.bind_call(owner.new, probe) }]
    end
  end
  let(:attributes) do
    { caller_sha256: Digest::SHA256.hexdigest(source), declarations: declarations,
      probe_sha256: Digest::SHA256.hexdigest(probe), readings: readings }
  end
  let(:evidence) { Legion::Extensions::Eval::Helpers::InterfaceEvidence.new(**attributes) }
  let(:options) do
    { comparison: 'measured_public_interface', public_interface: site, fixture_measurements: evidence, measurement_id: evidence.id }
  end
  let(:control) { variant('graphemes(value)') }

  def variant(expression)
    before.merge('counter.rb' => source.sub('bytes(value)', expression))
  end

  def assess(input = control, config: options, reference: control, original: before)
    Legion::Extensions::Eval::Client.new(**config).compare_fixtures(before: original, candidate: input, reference: reference)
  end

  def expect_withheld(result)
    expect(result).to include(success: false, status: :unassessed, executed: false)
    expect(result).not_to have_key(:counterexample)
  end

  it 'requires an explicit independent contract and preserves the missing-member comparison' do
    result = assess
    expect(result).to include(method: described_class::METHOD, measurement_id: evidence.id, status: :passed,
                              success: true, verified: true, executed: false)
    expect(result.dig(:before, :checks)).to eq(scope: true, syntax: true, call_preserved: true, public_interface: false)
    expect(result.dig(:reference, :passed)).to be(true)
    expect(assess(config: options.except(:comparison))).to include(method: 'static_public_interface', reason: :invalid_baseline, verified: false)
    expect_withheld(assess(original: control))
    expect_withheld(assess(reference: before))
  end

  it 'allows two alternatives to share a failure and reports only the observed discrepancy' do
    %w[characters fallback].each do |name|
      result = assess(variant("#{name}(value)"))
      expect(result).to include(success: false, status: :failed, verified: true, executed: false)
      expect(result[:counterexample]).to eq(evidence_id: evidence.id, observation: {
                                              source: 'trusted_host_control', measured: true, criterion: 'public_interface',
                                              control: 'units', attempted_operation: name, expected_count: 1, observed_count: 2
                                            })
      expect(Legion::JSON.dump(result)).not_to include('graphemes', probe)
    end
  end

  it 'withholds both matching targets when the probe cannot distinguish the approved result' do
    duplicate = site.merge(method: owner.public_instance_method(:characters))
    %w[characters fallback].each do |name|
      result = assess(variant("#{name}(value)"), reference: variant('characters(value)'), config: options.merge(public_interface: duplicate))
      expect_withheld(result)
      expect(result).to include(reason: :invalid_measurement, verified: false)
    end
  end

  it 'rejects a missing, changed or invalid observation table and a mismatched approval' do
    [options.except(:measurement_id), options.except(:fixture_measurements), options.except(:public_interface),
     options.merge(measurement_id: 'a' * 64), options.merge(fixture_measurements: { id: evidence.id })].each do |config|
      expect_withheld(assess(config: config))
    end
    [{ caller_sha256: 'a' * 64 }, { declarations: "#{declarations}\n" }, { readings: {} },
     { readings: readings.except(owner.public_instance_method(:bytes)) }].each do |change|
      invalid = Legion::Extensions::Eval::Helpers::InterfaceEvidence.new(**attributes, **change)
      expect_withheld(assess(config: options.merge(fixture_measurements: invalid, measurement_id: invalid.id)))
    end
  end

  it 'rejects stale members even if a different operation was selected' do
    bound = options
    owner.define_method(:fallback) { |_| raise 'new method' }
    expect_withheld(assess(config: bound))
  end

  it 'withholds unobserved or inaccessible operations and incorrect inputs' do
    expect_withheld(assess(variant('unobserved(value)')))
    expect_withheld(assess(variant('missing(value)')))
    expect_withheld(assess(variant('bytes(value)'), original: variant('unobserved(value)')))
    expect_withheld(assess(original: variant('bytes(*value)')))
    bound = options
    owner.send(:private, :characters)
    expect_withheld(assess(config: bound))
  end

  it 'keeps the receiver, arguments, declarations and entire surrounding program in scope' do
    [variant("graphemes('changed')"), control.merge('counter.rb' => control['counter.rb'].sub('counter.', 'other.')),
     control.merge('context.rb' => "#{declarations}\n"), variant('graphemes(value) if ready')].each do |input|
      result = assess(input)
      expect(result).to include(success: false, status: :failed, executed: false)
      expect(result.dig(:candidate, :checks, :call_preserved)).to be(false)
    end
  end

  it 'does not accept a measurement contract from a per-call argument' do
    client = Legion::Extensions::Eval::Client.new(public_interface: site)
    result = client.compare_fixtures(before: before, candidate: control, reference: control, **options)
    expect(result).to include(method: 'static_public_interface', reason: :invalid_baseline, success: false)
  end

  context 'with independently measured requirements on the chosen operation' do
    let(:samples) { { plain: 'a', accent: 'é', combining: "e\u0301", line_break: "\r\n" } }
    let(:probe) { Legion::JSON.dump(samples) }
    let(:readings) do
      %i[bytes characters graphemes].to_h do |name|
        member = owner.public_instance_method(name)
        [member, samples.transform_values { |text| member.bind_call(owner.new, text) }]
      end
    end
    let(:site) { super().merge(method: owner.public_instance_method(:characters)) }
    let(:control) { variant('characters(value)') }
    let(:revision) { variant('graphemes(value)') }
    let(:enabled) { options.merge(retain_checks: true) }
    let(:authority) { Legion::Extensions::Eval::Helpers::InterfaceEvidence }
    let(:initial) { assess(before, config: enabled).fetch(:measures) }
    let(:revised) { assess(revision, config: enabled).fetch(:measures) }
    let(:correct) { assess(config: enabled).fetch(:measures) }

    it 'adds only the attempted counts while preserving each independent grade and original counterexample' do
      [before, revision, control].each do |input|
        expect(assess(input, config: enabled).except(:measures)).to eq(assess(input))
      end
      expect(initial).to eq(evidence_id: evidence.id, attempted_operation: 'bytes', retain: { 'plain' => 1, 'line_break' => 2 },
                            repair: { 'accent' => { expected: 1, observed: 2 }, 'combining' => { expected: 2, observed: 3 } })
      expect(Legion::JSON.dump(revised)).not_to match(/characters|bytes|fixture|ObservedCounter|counter\.rb/)
      expect(correct[:repair]).to be_empty
      expect(correct[:retain].size).to eq(samples.size)
    end

    it 'distinguishes a regression from a correction even when both attempts fail the same criterion' do
      [initial, revised].each { |row| expect(authority.valid_measures?(measures: row, failures: [:public_interface])).to be(true) }
      restored = Legion::JSON.load(Legion::JSON.dump(revised))
      expect(authority.valid_measures?(measures: restored, failures: ['public_interface'])).to be(true)
      expect(authority.measure_changes(before: initial, after: restored)).to eq(
        retained: ['plain'], resolved: ['accent'], regressed: ['line_break'], unresolved: ['combining']
      )
      expect(authority.valid_measures?(measures: correct, failures: [])).to be(true)
      expect(authority.measure_changes(before: initial, after: correct)).to include(resolved: %w[accent combining], regressed: [], unresolved: [])
    end

    it 'requires an explicit local opt-in and a verified, unchanged call' do
      result = Legion::Extensions::Eval::Client.new(**options).compare_fixtures(before: before, candidate: revision, reference: control, retain_checks: true)
      expect(result).not_to have_key(:measures)
      expect(assess(revision, config: options.merge(retain_checks: 'true'))).not_to have_key(:measures)
      expect(assess(revision, config: enabled.except(:measurement_id))).not_to have_key(:measures)
      expect(assess(revision, config: enabled, reference: before)).not_to have_key(:measures)
      [nil, variant('fallback(value)'), variant('graphemes(42)'), variant('graphemes(value) if ready')].each do |input|
        expect(assess(input, config: enabled)).not_to have_key(:measures)
      end
    end

    it 'declines missing, colliding, invalid or contradictory measurements' do
      expect(authority.valid_measures?(measures: correct, failures: [:public_interface])).to be(false)
      expect(authority.valid_measures?(measures: revised, failures: [])).to be(false)
      [nil, initial.merge(extra: true), initial.merge(retain: {}, repair: {}), initial.merge(retain: { accent: 1 }),
       initial.merge(retain: initial[:retain].merge(plain: 1)), initial.merge(retain: { plain: -1 }),
       initial.merge(repair: { accent: { expected: 1, observed: 1 } }), initial.merge(repair: { accent: { expected: 1, observed: '2' } })].each do |row|
        expect(authority.valid_measures?(measures: row, failures: [:public_interface])).to be(false)
        expect(authority.measure_changes(before: row, after: revised)).to be_nil
      end
    end

    it 'compares only identical evidence, metric sets and expectations with consistent operation outcomes' do
      [revised.merge(evidence_id: 'a' * 64), revised.merge(attempted_operation: 'bytes'),
       revised.merge(retain: { 'plain' => 1 }), revised.merge(retain: revised[:retain].merge('plain' => 2))].each do |row|
        expect(authority.measure_changes(before: initial, after: row)).to be_nil
      end
      expect(authority.measure_changes(before: correct, after: correct.merge(attempted_operation: 'bytes'))).to be_nil
    end
  end
end
