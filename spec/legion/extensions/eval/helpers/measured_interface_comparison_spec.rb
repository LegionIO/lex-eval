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
end
