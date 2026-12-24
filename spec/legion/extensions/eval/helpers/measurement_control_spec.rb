# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/helpers/measurement_control'

RSpec.describe Legion::Extensions::Eval::Helpers::MeasurementControl do
  let(:owner) do
    stub_const('UnitCounter', Class.new do
      def octets(text) = text.bytesize
      def characters(text) = text.length
      def clusters(text) = text.grapheme_clusters.size
      def words(text) = text.split.size
    end)
  end
  let(:client) { Legion::Extensions::Eval::Client.new }
  let(:members) { %i[characters clusters octets words] }
  let(:caller_path) { 'lib/size.rb' }
  let(:source) { "# café\r\ndef size(counter, input)\r\n  counter.octets(input)\r\nend\r\n" }
  let(:declarations) do
    +<<~RUBY
      class UnitCounter
        def octets(text)
        end
        def characters(text)
        end
        def clusters(text)
        end
        def words(text)
        end
      end
    RUBY
  end
  let(:sources) { { caller_path => source, 'context.rb' => declarations } }
  let(:site) { { path: caller_path, line: 3 } }
  let(:case_id) { Digest::SHA256.hexdigest('approved comparison') }
  let(:primary) do
    observe({ plain: 'A', accent: 'é', combined: "e\u0301", newline: "\r\n" }, { plain: 1, accent: 1, combined: 2, newline: 2 })
  end
  let(:held_out) do
    observe({ flag: '🇳🇿', phrase: 'café', line: "x\r\n" }, { flag: 2, phrase: 4, line: 3 })
  end
  let(:target) { sources.merge(caller_path => source.sub('counter.octets', 'counter.characters')) }
  let(:evidence) do
    Legion::Extensions::Eval::Helpers::InterfaceEvidence.new(
      caller_sha256: Digest::SHA256.hexdigest(source), declarations: declarations, probe_sha256: primary[:probe_sha256],
      readings: primary[:readings].transform_keys { |name| owner.public_instance_method(name) }
    )
  end
  let(:document) do
    { case_id: case_id, receiver: 'counter', implementation_sha256: Digest::SHA256.file(__FILE__).hexdigest,
      reference_sha256: Digest::SHA256.hexdigest(target.fetch(caller_path)), primary: primary, held_out: held_out }
  end
  let(:options) do
    { document: Legion::JSON.load(Legion::JSON.dump(document)), case_id: case_id, sources: sources, location: site,
      choices: evidence.member_choices, measurement_id: evidence.id }
  end

  def observe(inputs, expected)
    rows = members.to_h do |name|
      member = owner.public_instance_method(name)
      [name, inputs.transform_values { |text| member.bind_call(owner.new, text) }]
    end
    { probe_sha256: Digest::SHA256.hexdigest(Legion::JSON.dump(inputs)), expected: expected, readings: rows }
  end

  def evaluate(control, candidate)
    reviewer = Legion::Extensions::Eval::Client.new(
      public_interface: control.public_interface, fixture_measurements: control.fixture_measurements,
      comparison: 'measured_public_interface', measurement_id: evidence.id, retain_checks: true
    )
    reviewer.compare_fixtures(before: sources, candidate: candidate, reference: control.reference)
  end

  it 'restores the full approved source from two independent controls without calling any operation' do
    input = options
    receiver = owner
    calls = TracePoint.new(:call) { |event| raise 'called the subject' if event.defined_class == receiver }
    calls.enable do
      control = client.measurement_control(**input)
      expect(control).to be_frozen
      expect(control.reference).to eq(target)
      expect(control.public_interface).to eq(site.merge(receiver: :counter, method: owner.public_instance_method(:characters)))
      expect(control.fixture_measurements.id).to eq(evidence.id)
      expect(control.inspect).not_to match(/characters|readings|counter\.octets/)
      expect(evaluate(control, target)).to include(success: true, status: :passed, verified: true, executed: false)
      failed = evaluate(control, sources.merge(caller_path => source.sub('counter.octets', 'counter.clusters')))
      expect(failed).to include(success: false, status: :failed, verified: true, executed: false)
      expect(failed.dig(:measures, :attempted_operation)).to eq('clusters')
      expect(Legion::JSON.dump(failed)).not_to match(/characters|flag|phrase|UnitCounter/)
    end
  end

  it 'keeps the control immutable without freezing or sharing mutable caller input' do
    control = client.measurement_control(**options)
    expect([control.reference, control.public_interface, control.fixture_measurements, *control.reference.values]).to all(be_frozen)
    original = control.reference.fetch('context.rb').dup
    declarations.replace('altered caller input')
    expect(control.reference.fetch('context.rb')).to eq(original)
    expect(client.measurement_control(**options)).to be_nil
  end

  it 'rejects an unbound case, altered locations, substituted source, implementation, reference or disclosure of the target' do
    [options.merge(case_id: 'd' * 64), options.merge(location: site.merge(line: 4)), options.merge(measurement_id: 'a' * 64),
     options.merge(sources: target), options.merge(sources: sources.merge('extra.rb' => '')),
     options.merge(choices: options[:choices].merge(names: options[:choices][:names].reverse))].each do |input|
      expect(client.measurement_control(**input)).to be_nil
    end
    [nil, {}, document.merge(implementation_sha256: '1' * 64), document.merge(reference_sha256: 'f' * 64),
     document.merge(receiver: 'other'), document.merge(answer: 'characters'), document.except(:held_out),
     document.merge(held_out: primary)].each do |item|
      expect(client.measurement_control(**options, document: item)).to be_nil
    end
  end

  it 'requires complete and consistent independently measured rows with the same unique winner' do
    %i[primary held_out].each do |label|
      profile = document.fetch(label)
      rows = profile.fetch(:readings)
      [profile.merge(expected: {}), profile.merge(expected: rows[:octets]), profile.merge(outcome: true),
       profile.merge(expected: profile[:expected].merge(unseen: 0)), profile.merge(readings: rows.except(:words)),
       profile.merge(readings: rows.merge(guess: rows[:words])), profile.merge(readings: rows.merge(words: rows[:characters])),
       profile.merge(readings: rows.merge('words' => rows[:words])), profile.merge(readings: rows.merge(words: { item: -1 }))].each do |changed|
        expect(client.measurement_control(**options, document: document.merge(label => changed))).to be_nil
      end
    end
  end

  it 'does not resolve classes named only in the document or trigger an autoload or missing-constant handler' do
    container = stub_const('Waiting', Module.new)
    container.autoload(:Counter, 'never_load_a_subject')
    allow(container).to receive(:const_missing).and_raise('unknown subject')
    %w[Waiting::Counter Waiting::NotHere].each do |name|
      changed = sources.merge('context.rb' => declarations.sub('UnitCounter', name))
      expect(client.measurement_control(**options, sources: changed, choices: options[:choices].merge(owner: name))).to be_nil
    end
    expect(container.autoload?(:Counter)).to eq('never_load_a_subject')
  end

  it 'withholds stale public members even if the missing operation was not the expected one' do
    original = options
    owner.send(:private, :words)
    expect(client.measurement_control(**original)).to be_nil
  end

  context 'when the original already meets the contract' do
    let(:source) { super().sub('counter.octets', 'counter.characters') }

    it 'has no genuine baseline failure to repair' do
      expect(client.measurement_control(**options)).to be_nil
    end
  end

  context 'when the call no longer accepts the measured input' do
    let(:source) { super().sub('octets(input)', 'octets(input, extra)') }

    it 'rejects even an independently matching file digest' do
      expect(client.measurement_control(**options)).to be_nil
    end
  end
end
