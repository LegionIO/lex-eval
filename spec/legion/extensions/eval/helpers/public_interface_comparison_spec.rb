# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'

RSpec.describe Legion::Extensions::Eval::Client, 'local public interface comparison' do
  let(:path) { 'lib/display.rb' }
  let(:api) do
    Class.new do
      def info(_message) = raise('the comparison cannot call this method')
      def notify(_message, tag:, priority: nil) = raise("unexpected call with #{tag} and #{priority}")
      def announce(_message) = nil

      private

      def hidden(_message) = nil
    end
  end
  let(:configuration) { { path: path, line: 2, receiver: :out, method: api.public_instance_method(:info) } }
  let(:client) { described_class.new(public_interface: configuration) }
  let(:before) do
    <<~'RUBY'
      def display(out, task, quiet)
        out.output.puts "Working on #{task}" unless quiet
      end
    RUBY
  end
  let(:candidate) { before.sub('out.output.puts', 'out.info') }
  let(:reference) { before.sub('out.output.puts ', 'out.info(').sub(' unless', ') unless') }

  def compare(proposal: candidate, original: before, reviewed: reference, reader: client, **)
    reader.compare_fixtures(before: { path => original }, candidate: { path => proposal }, reference: { path => reviewed })
  end

  it 'measures a missing member and accepts a different spelling of the verified call without invoking it' do
    expect(reference).not_to eq(candidate)
    result = compare
    expect(result).to include(method: 'static_public_interface', success: true, status: :passed, verified: true, executed: false)
    expect(result.dig(:before, :checks)).to eq(scope: true, syntax: true, call_preserved: true, public_interface: false)
    expect(result.dig(:candidate, :checks)).to eq(scope: true, syntax: true, call_preserved: true, public_interface: true)
    { before: before, candidate: candidate, reference: reference }.each do |role, text|
      expect(result.dig(role, :source_digests)).to eq(path => Digest::SHA256.hexdigest(text))
    end
  end

  it 'checks an independent native receiver and zero arguments' do
    config = configuration.merge(receiver: :label, method: String.public_instance_method(:empty?))
    report = compare(original: "def check(label)\n  label.is_empty\nend\n", proposal: "def check(label)\n  label.empty?()\nend\n",
                     reviewed: "def check(label)\n  label.empty?\nend\n", reader: described_class.new(public_interface: config))
    expect(report).to include(success: true, verified: true, executed: false)
    expect(report.dig(:before, :checks, :public_interface)).to be(false)
  end

  it 'checks a real loader signature without reading a file or assuming a runtime success' do
    loader = Legion::Settings::Loader
    config = configuration.merge(receiver: :loader, method: loader.public_instance_method(:load_file))
    reader = described_class.new(public_interface: config)
    original = "def read(loader, path) # résumé\r\n  loader.load_document(path, strict: true)\r\nend\r\n"
    repaired = original.sub('load_document', 'load_file')
    proposal = original.sub('load_document(path, strict: true)', 'load_file path, strict: true')
    expect(loader).not_to receive(:new)
    expect(compare(original: original, reviewed: repaired, proposal: proposal, reader: reader)).to include(status: :passed, executed: false)
    changed = proposal.sub('strict: true', 'strict: false')
    expect(compare(original: original, reviewed: repaired, proposal: changed, reader: reader)).to include(status: :failed)
  end

  it 'accepts a bare accessor and validates required and optional keywords' do
    reader = described_class.new(public_interface: configuration.merge(method: api.public_instance_method(:notify)))
    original = "def display\n  out.write(message, tag: :job, priority: 2)\nend\n"
    reviewed = original.sub('write', 'notify')
    report = compare(proposal: reviewed, original: original, reviewed: reviewed, reader: reader)
    expect(report).to include(status: :passed, verified: true)
    [reviewed.sub('tag: :job, ', ''), reviewed.sub('priority:', 'unknown:'), reviewed.sub('message, ', '')].each do |invalid|
      expect(compare(proposal: invalid, original: original, reviewed: reviewed, reader: reader).dig(:candidate, :checks, :public_interface)).to be(false)
    end
  end

  context 'when the approved operation lacks one required keyword' do
    let(:configuration) { super().merge(method: described_class.public_instance_method(:technical_findings)) }
    let(:before) { "def fetch(out:, active_tenant:, since:, limit:)\n  out.technical_findings(since: since, limit: limit)\nend\n" }
    let(:reference) { before.sub('findings(', 'findings(tenant_id: active_tenant, ') }
    let(:candidate) { before.sub('limit: limit)', 'limit: limit, tenant_id: active_tenant)') }

    it 'checks the reviewed caller binding independently of the keyword position without running the call' do
      %w[active_tenant account_scope].each do |parameter|
        original, reviewed, proposed = [before, reference, candidate].map { |source| source.gsub('active_tenant', parameter) }
        report = compare(original: original, reviewed: reviewed, proposal: proposed)
        expect(report).to include(status: :passed, verified: true, executed: false, method: 'static_public_interface')
        expect(report.dig(:before, :checks)).to eq(scope: true, syntax: true, call_preserved: true, public_interface: false)
        expect(report.dig(:candidate, :checks).values).to all(be(true))
        expect(Legion::JSON.dump(report)).not_to match(/technical_findings|#{parameter}|tenant_id/)
      end
    end

    it 'fails absent, crossed, misdirected and literal values even when Ruby would accept the keyword' do
      changes = %w[account_scope since nil active_tenant.call].map { |value| candidate.sub('tenant_id: active_tenant', "tenant_id: #{value}") }
      [before, *changes].each do |text|
        result = compare(proposal: text)
        expect(result).to include(status: :failed, verified: true, executed: false)
        expect(result.dig(:candidate, :checks)).to eq(scope: true, syntax: true, call_preserved: true, public_interface: false)
      end
    end

    it 'takes the binding from this reviewed reference even when another parameter is in scope' do
      first = compare(proposal: candidate.sub('tenant_id: active_tenant', 'tenant_id: since'))
      second = compare(proposal: candidate, reviewed: reference.sub('tenant_id: active_tenant', 'tenant_id: since'))
      expect([first, second]).to all(include(status: :failed, verified: true))
    end

    it 'requires both the control and the proposal to preserve each existing value including the sign of zero' do
      [['0.0', '-0.0'], ['150', '151'], ["'early'", "'late'"], [':day', ':week'], ['true', 'false'], %w[since limit]].each do |old, replacement|
        original = before.sub('since: since', "since: #{old}")
        fixed = reference.sub('since: since', "since: #{old}")
        changed = fixed.sub("since: #{old}", "since: #{replacement}")
        expect(compare(original: original, reviewed: fixed, proposal: fixed)).to include(status: :passed, executed: false)
        expect(compare(original: original, reviewed: fixed, proposal: changed)).to include(status: :unassessed, executed: false)
        expect(compare(original: original, reviewed: changed, proposal: changed)).to include(status: :unassessed, reason: :invalid_reference)
      end
    end

    it 'handles positional inputs and shorthand keyword forwarding without revising an existing argument' do
      reader = described_class.new(public_interface: configuration.merge(method: api.public_instance_method(:notify)))
      original = "def send_notice(out, message, tag:)\n  out.notify(message)\nend\n"
      reviewed = original.sub('notify(message)', 'notify(message, tag: tag)')
      proposed = reviewed.sub('tag: tag', 'tag:')
      expect(compare(original: original, reviewed: reviewed, proposal: proposed, reader: reader)).to include(status: :passed, executed: false)
      changed = proposed.sub('notify(message', 'notify(tag')
      expect(compare(original: original, reviewed: reviewed, proposal: changed, reader: reader)).to include(status: :unassessed)
    end

    it 'leaves an assignment or a nested shadowed binding unassessed' do
      [before.sub('since: since', 'since: (active_tenant = since)'),
       before.sub('out.technical', '[since].each { |active_tenant| out.technical').sub('limit: limit)', 'limit: limit) }')].each do |original|
        reviewed = original.sub('findings(', 'findings(tenant_id: active_tenant, ')
        expect(compare(original: original, reviewed: reviewed, proposal: reviewed)).to include(status: :unassessed, verified: false)
      end
    end

    it 'withholds a grade for an unrelated edit to the caller, original arguments, operation or context file' do
      changes = [
        candidate.sub('def fetch', 'def other'), candidate.sub('limit: limit', 'limit: since'),
        candidate.sub('out.', 'other.'), candidate.sub('technical_findings', 'search'), candidate.sub('out.', 'out&.'),
        candidate.sub('since: since', 'independent_only: true, since: since'), candidate.sub('since: since', 'since: since, **opts'),
        candidate.sub('since: since', 'since: since, tenant_id: since'), candidate.sub('out.', 'return; out.')
      ]
      changes.each do |text|
        expect(compare(proposal: text)).to include(status: :unassessed, success: false, executed: false)
      end
      sources = { path => before, 'context/client.rb' => 'class Client; end' }
      proposed = { path => candidate, 'context/client.rb' => 'class Replacement; end' }
      expect(client.compare_fixtures(before: sources, candidate: proposed, reference: sources.merge(path => reference)))
        .to include(status: :unassessed, success: false, executed: false)
    end

    it 'requires a single supported omission and an independent direct parameter read' do
      controls = %w[absent nil active_tenant.call].map { |value| reference.sub('tenant_id: active_tenant', "tenant_id: #{value}") }
      [before, reference.sub('limit: limit', 'limit: since'), *controls].each do |invalid|
        expect(compare(reviewed: invalid)).to include(status: :unassessed, verified: false, reason: :invalid_reference)
      end
      [reference, before.sub('since: since, ', ''), before.sub('since: since, ', '**values, '),
       before.sub('technical_findings', 'technical_finding')].each do |invalid|
        expect(compare(original: invalid)).to include(status: :unassessed, verified: false)
      end
    end
  end

  it 'keeps nested literals in a missing-method repair while permitting argument spacing changes' do
    original = "def display(out)\n  out.show([0.0, 9])\nend\n"
    control = original.sub('show', 'info')
    proposal = control.sub('0.0, 9', '0.0,9')
    expect(compare(original: original, reviewed: control, proposal: proposal)).to include(status: :passed)
    expect(compare(original: original, reviewed: control, proposal: proposal.sub('0.0', '-0.0'))).to include(status: :failed)
  end

  it 'rejects a changed receiver, argument, condition, extra statement, nested call and uninvoked example' do
    mutations = [
      candidate.sub('out.info', 'other.info'),
      candidate.sub('out.info', 'out&.info'),
      candidate.sub('out.info', 'out.hidden'),
      candidate.sub('out.info', 'out.announce'),
      candidate.sub('out.info', 'out.info.call'),
      candidate.sub('out.info', 'out.public_send :info,'),
      candidate.sub('out.info', 'return; out.info'),
      candidate.sub('out.info', 'false && out.info'),
      candidate.sub('out.info', '# out.info'),
      candidate.sub('unless quiet', 'if quiet'),
      candidate.sub('unless quiet', 'if false'),
      candidate.sub('unless quiet', 'unless quiet; unrelated'),
      candidate.sub('Working on', 'Completed'),
      candidate.sub('task}', 'other}'),
      candidate.sub(' unless', ', 2 unless'),
      candidate.sub('def display', 'def replacement'),
      candidate.sub('out.info', 'out.info('),
      "def display(out, task, quiet)\nend\n"
    ]
    mutations.each do |text|
      expect(text).not_to eq(candidate)
      expect(compare(proposal: text)).to include(status: :failed, success: false, verified: true, executed: false)
    end
  end

  it 'refuses an absent, private, stale, variadic-native or non-method declaration' do
    declarations = [
      {}, false, configuration.merge(line: 0), configuration.merge(path: '../display.rb'), configuration.merge(receiver: 'out'),
      configuration.merge(method: api.instance_method(:hidden)), configuration.merge(method: 'info'),
      configuration.merge(method: String.public_instance_method(:downcase)), configuration.merge(more: true)
    ]
    declarations.each do |declaration|
      reader = described_class.new(public_interface: declaration)
      expect(compare(reader: reader)).to include(status: :unassessed, reason: :invalid_measurement, verified: false, executed: false)
    end
    prepared = client
    api.send(:private, :info)
    expect(compare(reader: prepared)).to include(reason: :invalid_measurement, status: :unassessed)
  end

  it 'cannot infer a missing method from a public method with a behavior defect or a dynamic receiver' do
    [candidate, before.sub('output.puts', 'announce')].each do |working|
      expect(compare(original: working)).to include(status: :unassessed, reason: :invalid_baseline, verified: false)
    end
    dynamic = Class.new do
      def info(_message) = nil
      def method_missing(*) = nil
      def respond_to_missing?(*) = true
    end
    reader = described_class.new(public_interface: configuration.merge(method: dynamic.public_instance_method(:info)))
    expect(compare(reader: reader)).to include(status: :unassessed, reason: :invalid_measurement, verified: false)
  end

  it 'does not award a verdict for ambiguous sites or unsupported argument forwarding' do
    both = before.sub('out.output.puts', 'out.other; out.output.puts')
    expect(compare(original: both)).to include(status: :unassessed, reason: :invalid_baseline)
    ['*values', '**values', 'value, &block'].each do |arguments|
      original = "def display(out, values)\n  out.printing(#{arguments})\nend\n"
      replacement = original.sub('printing', 'info')
      expect(compare(original: original, reviewed: replacement, proposal: replacement)).to include(status: :unassessed, verified: false)
    end
  end

  it 'requires a passing reference and a real candidate' do
    [nil, before, reference.sub('unless quiet', 'if false'), reference.sub('out.info', 'out.announce')].each do |invalid|
      expect(compare(reviewed: invalid)).to include(success: false, status: :unassessed, reason: :invalid_reference, verified: false)
    end
    [nil, "invalid\0", candidate.encode(Encoding::UTF_16LE)].each do |missing|
      expect(compare(proposal: missing)).to include(success: false, status: :unassessed, reason: :missing_candidate, verified: true)
    end
  end

  it 'retains the scope and bytes of all unselected files' do
    other = 'lib/other.rb'
    base = { path => before, other => "thing\n" }
    fixed = base.merge(path => candidate)
    control = base.merge(path => reference)
    expect(client.compare_fixtures(before: base, candidate: fixed, reference: control)).to include(status: :passed)
    [fixed.except(other), fixed.merge(other => "changed\n"), fixed.merge('lib/extra.rb' => 'other')].each do |changed|
      expect(client.compare_fixtures(before: base, candidate: changed, reference: control)).to include(status: :failed, success: false)
    end
  end

  it 'never accepts a per-comparison interface or serializes the approved method into a result' do
    report = described_class.new.compare_fixtures(before: { path => before }, candidate: { path => candidate },
                                                  reference: { path => reference }, public_interface: configuration)
    expect(report).to include(status: :unassessed, method: 'static_fixture_checks')
    expect(Legion::JSON.dump(compare)).not_to include('UnboundMethod', 'Working on', 'info')
  end

  it 'returns only closed method names, criterion labels and descriptions' do
    expected = {
      'static_fixture_checks'     => %i[scope syntax examples_preserved inert_actors isolated_settings],
      'static_public_interface'   => %i[scope syntax call_preserved public_interface],
      'measured_public_interface' => %i[scope syntax call_preserved public_interface]
    }
    expected.each do |name, keys|
      contract = client.comparison_contract(method: name)
      expect(contract.keys).to eq(%i[method requirements])
      expect(contract[:method]).to eq(name)
      expect(contract[:requirements].keys).to eq(keys)
      expect(contract[:requirements].values).to all(be_a(String))
      expect(contract[:requirements]).to be_frozen
      expect(contract.inspect).not_to include('Working on', 'info', path)
    end
    expect(client.comparison_contract(method: 'other')).to be_nil
  end
end
