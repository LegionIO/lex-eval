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

  describe 'declared method choices' do
    let(:selection) { { owner: 'ObservedFixture', names: %w[emit record] } }
    let(:observations) { readings.select { |method, _| %i[emit record].include?(method.name) } }
    let(:measured) { described_class.new(**attributes, readings: observations.to_a.reverse.to_h) }

    def declared?(choices: selection, text: declarations)
      described_class.declared_choices?(declarations: text, choices: choices)
    end

    it 'lists only measured operations in stable order without identifying a result' do
      expect(measured.member_choices).to eq(selection)
      expect(measured.member_choices).to be_frozen
      expect(measured.member_choices[:names]).to be_frozen
      expect(declared?(choices: measured.member_choices)).to be(true)
      expect(declared?(choices: selection.merge(names: ['emit']))).to be(true)
      expect(selection.merge(names: ['emit'])).not_to eq(measured.member_choices)
      expect(described_class.new(**attributes, readings: observations).id).to eq(measured.id)
      expect(described_class.new(**attributes, readings: {}).member_choices).to be_nil
    end

    it 'checks the declared owner without resolving or loading it' do
      owner_name = 'UnloadedWitness::Sink'
      entry = selection.merge(owner: owner_name)
      body = declarations.sub('ObservedFixture', 'Sink')
      expect(Object.const_defined?(:UnloadedWitness, false)).to be(false)
      expect(declared?(choices: entry, text: "module UnloadedWitness\n#{body}\nend")).to be(true)
      expect(declared?(choices: entry, text: declarations.sub('ObservedFixture', owner_name))).to be(true)
      expect(declared?(choices: selection, text: "module UnloadedWitness\n#{body}\nend")).to be(false)
      expect(Object.const_defined?(:UnloadedWitness, false)).to be(false)
    end

    it 'rejects inherited and mixed methods even when their names match the file' do
      child = stub_const('ChildWitness', Class.new(owner) do
        def record(value, note = nil, level:, priority: 0) = raise("unexpected #{value} #{note} #{level} #{priority}")
      end)
      inputs = observations.to_h { |method, values| [child.public_instance_method(method.name), values] }
      source = declarations.sub('ObservedFixture', 'ChildWitness')
      expect(described_class.new(**attributes, readings: inputs, declarations: source).member_choices).to be_nil
      expect(described_class.new(**attributes, readings: observations, declarations: source).member_choices).to be_nil
      expect(described_class.new(**attributes, readings:     observations,
                                               declarations: declarations.sub('emit(value', 'emit(other')).member_choices).to be_nil
    end

    it 'does not expose an owner that the declaration contract cannot represent' do
      fixture = stub_const('Métrique', Class.new do
        def emit = raise('unexpected invocation')
      end)
      text = "class Métrique\n  def emit; end\nend"
      rows = { fixture.public_instance_method(:emit) => { submitted: 1 } }
      table = described_class.new(**attributes, declarations: text, readings: rows)
      expect(table.id).not_to be_nil
      expect(table.member_choices).to be_nil
    end

    it 'withdraws the choices when a measured method becomes private' do
      expect(measured.member_choices).to eq(selection)
      owner.send(:private, :record)
      expect(measured.member_choices).to be_nil
    end

    it 'withdraws a stale table even when the replacement still has the same signature' do
      expect(measured.member_choices).to eq(selection)
      owner.define_method(:emit) { |value, note = nil, level:, priority: 0| raise "unexpected #{value} #{note} #{level} #{priority}" }
      expect(measured.member_choices).to be_nil
    end

    it 'rejects malformed and ambiguous declarations without running any supplied code' do
      invalid = [nil, 17, '', 'class ObservedFixture', "#{declarations}\0", declarations.encode(Encoding::UTF_16),
                 "\xFF".b.force_encoding(Encoding::UTF_8), "#{declarations}\n#{declarations}",
                 declarations.sub('  def emit', "  attr_reader :emit\n  def emit"),
                 declarations.sub('  def emit', "  private\n  def emit"),
                 declarations.sub('  def emit', '  def self.emit'),
                 declarations.sub('ObservedFixture', 'ObservedFixture < Parent'),
                 declarations.sub('  def emit', "  raise 'never run'\n  def emit"),
                 declarations.sub('  def emit', "  def emit; end\n  def emit")]
      invalid.each { |source| expect(declared?(text: source)).to be(false) }
    end

    it 'refuses unknown fields, invalid names, missing members and out-of-order lists' do
      invalid = [nil, [], { owner: 'ObservedFixture' }, { 'owner' => 'ObservedFixture', 'names' => ['emit'] },
                 selection.merge(expected: 'emit'), selection.merge(owner: '::ObservedFixture'),
                 selection.merge(owner: 'ObservedFixture::'), selection.merge(owner: :ObservedFixture),
                 selection.merge(owner: 'OtherFixture'), selection.merge(names: []), selection.merge(names: 'emit'),
                 selection.merge(names: ['emit', nil]), selection.merge(names: %w[emit emit]),
                 selection.merge(names: %w[record emit]), selection.merge(names: %w[emit missing])]
      invalid.each { |choices| expect(declared?(choices: choices)).to be(false) }
      readers = declarations.sub('  def emit', "  attr_reader :size\n  def emit")
      expect(declared?(text: readers, choices: selection.merge(names: ['size']))).to be(false)
      %w[emit= [] + Émettre].each do |name|
        text = "class ObservedFixture\n  def #{name}(value)\n  end\nend"
        expect(declared?(text: text, choices: selection.merge(names: [name]))).to be(false)
      end
    end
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
