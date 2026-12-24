# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/helpers/interface_evidence'

RSpec.describe Legion::Extensions::Eval::Helpers::InterfaceEvidence do
  let(:owner) do
    stub_const('ObservedFixture', Class.new do
      def emit(value, note = nil, level:, priority: 0) = raise("unexpected invocation #{value}, #{note}, #{level}, #{priority}")
      def record(value, note = nil, level:, priority: 0) = raise("unexpected invocation #{value}, #{note}, #{level}, #{priority}")
      def query(category:, limit: 10) = raise("unexpected invocation #{category}, #{limit}")
      def batch(head, *items, **fields) = raise("unexpected invocation #{head}, #{items}, #{fields}")
      def reset = raise('unexpected invocation')
    end)
  end
  let(:declarations) do
    <<~RUBY
      class ObservedFixture
        def emit(value, note = nil, level:, priority: 0)
        end
        def record(value, note = nil, level:, priority: 0)
        end
        def query(category:, limit: 10)
        end
        def batch(head, *items, **fields)
        end
        def reset
        end
      end
    RUBY
  end
  let(:operation) { :emit }
  let(:original) { "previous(17, 'red', level: :info, priority: 12)" }
  let(:source) { "def issue(sink)\n  sink.#{original}\nend\n" }
  let(:before) { { 'caller.rb' => source, 'interface.rb' => declarations } }
  let(:reviewed) { before.merge('caller.rb' => source.sub('previous', operation.to_s)) }
  let(:site) { { path: 'caller.rb', line: 2, receiver: :sink, method: owner.public_instance_method(operation) } }
  let(:readings) do
    owner.public_instance_methods(false).to_h do |method|
      [owner.public_instance_method(method), { submitted: 8, rows_written: method == :record ? 19 : 4 }]
    end
  end
  let(:attributes) do
    { caller_sha256: Digest::SHA256.hexdigest(source), declarations: declarations, probe_sha256: '1' * 64, readings: readings }
  end
  let(:evidence) { described_class.new(**attributes) }
  let(:candidate) { before.merge('caller.rb' => source.sub('previous', 'record')) }

  def compare(input: candidate, measured: evidence, reference: reviewed, **)
    Legion::Extensions::Eval::Client.new(public_interface: site, fixture_measurements: measured)
                                    .compare_fixtures(before: before, candidate: input, reference: reference)
  end

  def observation(expression)
    proposal = before.merge('caller.rb' => source.sub(original, expression))
    report = compare(input: proposal)
    expect(report.except(:counterexample)).to eq(compare(input: proposal, measured: nil))
    report.dig(:counterexample, :observation)
  end

  it 'uses the approved metric with no limits based on its domain' do
    report = compare
    expect(report.except(:counterexample)).to eq(compare(measured: nil))
    expect(report[:counterexample]).to eq(evidence_id: evidence.id, observation: {
                                            source: 'trusted_host_control', measured: true, criterion: 'public_interface', control: 'rows_written',
      attempted_operation: 'record', expected_count: 4, observed_count: 19
                                          })
    expect(report).to include(status: :failed, executed: false)
    expect(Legion::JSON.dump(report[:counterexample])).not_to include('emit', '"red"', 'caller.rb')
  end

  it 'uses the actual positional and keyword signature and suppresses dynamic arguments' do
    expect(observation("emit(17, 'red', 50, level: :info)")).to include(
      observed_input: { minimum: 1, maximum: 2, supplied: 3, missing_keywords: 0, extra_keywords: 0 }
    )
    expect(observation("emit(17, 'red', other: 12)")).to include(
      observed_input: { minimum: 1, maximum: 2, supplied: 2, missing_keywords: 1, extra_keywords: 1 }
    )
    expect(observation('emit(*values, **config)')).to be_nil
    expect(observation('emit(17, **config)')).to be_nil
  end

  it 'reports only one changed literal by position' do
    expect(observation("emit(17, 'green', level: :info, priority: 12)")).to eq(
      source: 'syntax_tree', criterion: 'call_preserved', control: 'changed_literal', argument_kind: 'positional', argument_position: 2
    )
    expect(observation("emit(17, 'red', level: :info, priority: 33)")).to include(argument_kind: 'keyword', argument_position: 2)
    expect(observation("emit(18, 'red', level: :debug, priority: 12)")).to be_nil
    expect(observation('emit(17, dynamic(), level: :info, priority: 12)')).to be_nil
  end

  context 'with keyword inputs only' do
    let(:operation) { :query }
    let(:original) { 'previous(category: :sports, limit: 20)' }

    it 'counts missing and extra keys independently' do
      expect(observation('query(unrelated: 2)')).to include(
        observed_input: { minimum: 0, maximum: 0, supplied: 0, missing_keywords: 1, extra_keywords: 1 }
      )
    end
  end

  context 'with arbitrary numbers of positional and keyword arguments' do
    let(:operation) { :batch }
    let(:original) { 'previous(42, 53, 64, extra: :item)' }

    it 'preserves the unbounded maximum and detects a missing required argument' do
      expect(observation('batch(extra: :item)')).to include(
        observed_input: { minimum: 1, maximum: nil, supplied: 0, missing_keywords: 0, extra_keywords: 0 }
      )
      expect(observation('batch(42, 53, 64, extra: :other)')).to include(argument_kind: 'keyword', argument_position: 1)
    end
  end

  context 'with no parameters' do
    let(:operation) { :reset }
    let(:original) { 'previous' }

    it 'reports the real zero-argument signature' do
      expect(observation('reset(1)')).to include(
        observed_input: { minimum: 0, maximum: 0, supplied: 1, missing_keywords: 0, extra_keywords: 0 }
      )
    end
  end

  it 'withholds invalid evidence, extra context, unsupported members and ambiguous failures' do
    invalid = [attributes.merge(readings: {}), attributes.merge(caller_sha256: '2' * 64), attributes.merge(probe_sha256: 'stale'),
               attributes.merge(readings: readings.transform_values { |row| row.merge(arbitrary: 'untrusted') }),
               attributes.merge(readings: readings.transform_values { |row| row.merge(rows_written: 42) }),
               attributes.merge(declarations: declarations.sub('record(value, note = nil, level:, priority: 0)', 'record(data)'))]
    invalid.each { |attrs| expect(compare(measured: described_class.new(**attrs))).not_to have_key(:counterexample) }
    expect(compare(measured: { evidence_id: evidence.id })).not_to have_key(:counterexample)
    expect(compare(input: reviewed)).not_to have_key(:counterexample)
    expect(compare(input: candidate.merge('interface.rb' => "#{declarations}\n"))).not_to have_key(:counterexample)
    expect(compare(input: candidate.merge('caller.rb' => candidate['caller.rb'].sub('red', 'other')))).not_to have_key(:counterexample)
    expect(compare(reference: before)).not_to have_key(:counterexample)
    expect(compare(input: before)).not_to have_key(:counterexample)
  end

  it 'rejects inconsistent, nonnumeric and out-of-range measurements' do
    [-1, 1.5, 0x1_0000_0000, nil, 'item'].each do |value|
      rows = readings.transform_values { |row| row.merge(submitted: value) }
      expect(described_class.new(**attributes, readings: rows).id).to be_nil
    end
    rows = readings.merge(site[:method] => { different_key: 3 })
    expect(described_class.new(**attributes, readings: rows).id).to be_nil
    expect(described_class.valid?(observation: compare[:counterexample][:observation].merge(note: 'extra'), failures: [:public_interface])).to be(false)
  end

  it 'pins the loaded methods and the trusted source' do
    expect(evidence.id).to match(/\A[0-9a-f]{64}\z/)
    expect(described_class.new(**attributes, readings: readings.to_a.reverse.to_h).id).to eq(evidence.id)
    expect(described_class.new(**attributes, probe_sha256: '3' * 64).id).not_to eq(evidence.id)
    owner.send(:private, :record)
    expect(compare).not_to have_key(:counterexample)
  end

  it 'declines malformed or incompatible text in the local proof' do
    ["\xFF".b.force_encoding(Encoding::UTF_8), 'text'.encode(Encoding::UTF_16LE), "\0"].each do |value|
      expect(described_class.new(**attributes, caller_sha256: value).id).to be_nil
      expect(described_class.new(**attributes, readings: readings.transform_values { { value => 10 } }).id).to be_nil
    end
    expect(described_class.new(**attributes, declarations: "#{declarations}\0").id).to be_nil
  end

  it 'rejects unrelated, nested, hidden, duplicated and conditional declarations' do
    listed = declarations.sub("class ObservedFixture\n", "class ObservedFixture\n  attr_reader :size\n")
    expect(described_class.new(**attributes, declarations: listed).id).to match(/\A[0-9a-f]{64}\z/)
    invalid = [declarations.sub('ObservedFixture', 'DifferentOwner'), "module Another\n#{declarations}\nend",
               declarations.sub('  def emit', "  private\n  def emit"),
               declarations.sub('  def emit', "  def emit(x)\n  end\n  def emit"),
               declarations.sub('  def emit', "  attr_reader :emit\n  def emit"),
               "if false\n#{declarations}\nend", "#{declarations}\n#{declarations}"]
    invalid.each { |source| expect(described_class.new(**attributes, declarations: source).id).to be_nil }
  end

  it 'requires fresh measurements when the expected operation changes' do
    original_reading = evidence
    owner.define_method(:emit) { |_value, _note = nil, level:, priority: 0| raise "unexpected #{level} #{priority}" }
    refreshed = site.merge(method: owner.public_instance_method(:emit))
    evaluator = Legion::Extensions::Eval::Client.new(public_interface: refreshed, fixture_measurements: original_reading)
    result = evaluator.compare_fixtures(before: before, candidate: candidate, reference: reviewed)
    expect(result).to include(verified: true, status: :failed, executed: false)
    expect(result).not_to have_key(:counterexample)
  end
end
