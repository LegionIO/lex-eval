# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'
require 'tmpdir'
require 'fileutils'
require 'securerandom'
require 'time'

RSpec.describe Legion::Extensions::Eval::Client, 'native blind check comparison contract' do
  around do |example|
    Dir.mktmpdir('native-comparison-spec-') do |directory|
      @directory = directory
      @records = {}
      @arms = %w[arm-q arm-r arm-v]
      @implementations = @arms.to_h { |arm| [arm, Digest::SHA256.hexdigest("operator implementation #{arm}")] }
      @nonce = 'a' * 64
      Legion::Settings.with_overlay(codegen: { self_generate: { validation: { run_specs: true } } }) { example.run }
    end
  end

  def digest(value:)
    canonical = case value
                when Hash then value.sort_by { |key, _| key.to_s }.to_h.transform_values { |item| canonical_value(value: item) }
                else value
                end
    Digest::SHA256.hexdigest(Legion::JSON.dump(canonical))
  end

  def canonical_value(value:)
    case value
    when Hash then value.sort_by { |key, _| key.to_s }.to_h.transform_values { |item| canonical_value(value: item) }
    when Array then value.map { |item| canonical_value(value: item) }
    else value
    end
  end

  def execution_reader
    records = @records
    authenticate = method(:digest)
    Object.new.tap do |reader|
      reader.define_singleton_method(:call) do |reference:, expectation:|
        proof = records[reference.fetch(:id)]
        next unless proof && proof[:record_sha256] == reference[:record_sha256]
        next unless authenticate.call(value: proof.except(:record_sha256)) == reference[:record_sha256]
        next unless expectation.all? { |key, value| !proof.key?(key) || proof[key] == value }

        proof
      end
    end
  end

  def client
    @client ||= described_class.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new(evidence: true),
                                    comparison_root: File.join(@directory, 'comparison'), execution_reader: execution_reader)
  end

  def source(answer:, retained: true)
    "module NativeCheckSubject; def self.result = { answer: #{answer}, retained_one: #{retained}, retained_two: 'kept' }; end"
  end

  def suite(expected:)
    <<~RUBY
      RSpec.describe NativeCheckSubject do
        it('new requirement') { expect(described_class.result.fetch(:answer)).to eq(#{expected}) }
        it('existing first obligation') { expect(described_class.result.fetch(:retained_one)).to be(true) }
        it('existing second obligation') { expect(described_class.result.fetch(:retained_two)).to eq('kept') }
      end
    RUBY
  end

  def pinned_file(name:, bytes:)
    path = File.join(@directory, name)
    File.binwrite(path, bytes)
    { path: path, sha256: Digest::SHA256.hexdigest(bytes) }
  end

  def issue(case_id:, code:, parent: nil, arm_id: nil, native_evaluation: nil)
    proof = {
      producer_kind: 'operator_fixture', case_id: case_id, raw_source_sha256: Digest::SHA256.hexdigest(code),
      parent: parent, reset_sha256: Digest::SHA256.hexdigest("frozen reset #{case_id}"),
      request_id: SecureRandom.hex(16), job_ref: { pid: Process.pid, id: SecureRandom.hex(12) },
      observed_at: Time.now.utc.iso8601(6), common_pins: { execution_kind: 'operator_fixture' }
    }
    proof[:execution] = native_evaluation if native_evaluation
    if arm_id
      proof[:arm_id] = arm_id
      proof[:implementation_sha256] = @implementations.fetch(arm_id)
    end
    proof[:id] = digest(value: proof)
    proof[:record_sha256] = digest(value: proof)
    @records[proof[:id]] = proof
    { kind: 'operator_fixture', id: proof[:id], record_sha256: proof[:record_sha256] }
  end

  def origin_binding(subject: 'arm-v')
    { comparison_id: 'opaque-comparison', subject_arm_id: subject,
      comparator_arm_ids: (@arms - [subject]).sort, implementation_digests: @implementations, nonce: @nonce }
  end

  def plan
    expect(client).to respond_to(:freeze_check_comparison)
    @plan ||= begin
      cases = (1..3).map do |number|
        case_id = "case-#{number}"
        spec = suite(expected: number)
        spec_file = pinned_file(name: "#{case_id}-spec.rb", bytes: spec)
        prelude = @empty_prelude ? '' : "# frozen_string_literal: true\n"
        prelude_file = pinned_file(name: "#{case_id}-prelude.rb", bytes: prelude)
        checks = (1..3).map do |index|
          native_id = "./spec/generated_spec.rb[1:#{index}]"
          { check_id: "check-#{index}", native_rspec_id: native_id,
            opaque_example_id: Digest::SHA256.hexdigest(Legion::JSON.dump([spec_file[:sha256], native_id])) }
        end
        baseline_code = source(answer: 0)
        native = described_class.new(spec_runner: Legion::Extensions::Eval::Helpers::SpecRunner.new(evidence: true)).evaluate_behavior(
          code: "#{prelude}\n#{baseline_code}", spec_code: spec
        )
        { case_id: case_id, spec_file: spec_file, prelude_file: prelude_file,
          mapping_file: pinned_file(name: "#{case_id}-mapping.json", bytes: Legion::JSON.dump({ required_checks: checks })),
          control_file: pinned_file(name: "#{case_id}-control.json", bytes: Legion::JSON.dump({ required_examples: 3 })),
          original_source_sha256: Digest::SHA256.hexdigest(baseline_code), prior_positive_check_ids: %w[check-2 check-3],
          shared_parent: issue(case_id: case_id, code: baseline_code, native_evaluation: native),
          reset_sha256: Digest::SHA256.hexdigest("frozen reset #{case_id}") }
      end
      order = cases.each_with_index.flat_map do |entry, index|
        @arms.rotate(index).map { |arm| { arm_id: arm, case_id: entry[:case_id] } }
      end
      { schema_version: 1, comparison_id: 'opaque-comparison', arms: @arms, cases: cases, order: order,
        common_pins: { execution_kind: 'operator_fixture' }, origin_commitment_sha256: digest(value: origin_binding) }
    end
  end

  def frozen_plan
    @frozen_plan ||= client.freeze_check_comparison(plan: plan).tap { |result| expect(result).to include(status: 'sealed') }
  end

  def attempt(arm_id:, case_id:, answer:, retained: true)
    entry = plan[:cases].find { |item| item[:case_id] == case_id }
    code = source(answer: answer, retained: retained)
    ref = issue(case_id: case_id, arm_id: arm_id, code: code, parent: entry.fetch(:shared_parent))
    result = client.evaluate_check_vector(plan_id: frozen_plan.fetch(:plan_id), arm_id: arm_id, case_id: case_id,
                                          source: code, execution_binding: ref)
    { result: result, reference: ref, source: code }
  end

  def populate(regression: false, equal: false)
    frozen_plan
    plan[:order].each do |slot|
      number = slot[:case_id].split('-').last.to_i
      repaired = equal ? number == 1 : (slot[:arm_id] == 'arm-v' || (slot[:arm_id] == 'arm-q' && number == 1))
      retained = !(regression && slot[:arm_id] == 'arm-v' && number == 3)
      attempt(**slot, answer: repaired ? number : 0, retained: retained)
    end
  end

  def reveal(subject: 'arm-v')
    origin_binding(subject: subject)
  end

  it 'requires native comparison capabilities rather than accepting a supplied grade' do
    expect(client).to respond_to(
      :freeze_check_comparison, :evaluate_check_vector, :score_check_comparison, :decide_check_comparison
    )
  end

  it 'accepts a pinned empty prelude without changing the required checks' do
    @empty_prelude = true
    expect(frozen_plan).to include(status: 'sealed')
    expect(attempt(**plan[:order].first, answer: 1)[:result]).to include(status: 'assessed')
  end

  it 'scores actual native first-attempt vectors blindly and permits only a strict late revealed win' do
    populate
    score = client.score_check_comparison(plan_id: frozen_plan.fetch(:plan_id))
    expect(score).to include(status: 'scored', scores: { 'arm-q' => 1, 'arm-r' => 0, 'arm-v' => 3 })
    expect(score.to_s).not_to include(@nonce, *@implementations.values, 'subject_arm_id', 'raw_source_sha256')
    result = client.decide_check_comparison(plan_id: frozen_plan.fetch(:plan_id), reveal: reveal)
    expect(result).to include(status: 'win')
    expect(result.keys & %i[approved activated adopted]).to eq([])
  end

  it 'does not let a higher total win after losing a previously passing requirement' do
    populate(regression: true)
    score = client.score_check_comparison(plan_id: frozen_plan.fetch(:plan_id))
    expect(score[:scores]).to eq('arm-q' => 1, 'arm-r' => 0, 'arm-v' => 2)
    expect(client.decide_check_comparison(plan_id: frozen_plan.fetch(:plan_id), reveal: reveal)).to include(
      status: 'loss', reason: 'prior_positive_regression'
    )
  end

  it 'preserves an equal fully passing-case result as a tie' do
    populate(equal: true)
    client.score_check_comparison(plan_id: frozen_plan.fetch(:plan_id))
    expect(client.decide_check_comparison(plan_id: frozen_plan.fetch(:plan_id), reveal: reveal)).to include(status: 'tie')
  end

  it 'never replaces a failed first answer or reruns an exact delivery' do
    spawned = 0
    allow(Process).to receive(:spawn).and_wrap_original do |original, *args, **options|
      spawned += 1
      original.call(*args, **options)
    end
    frozen_plan
    slot = plan[:order].first
    first = attempt(**slot, answer: 0)
    count_after_first = spawned
    replay = client.evaluate_check_vector(plan_id: frozen_plan.fetch(:plan_id), **slot,
                                          source: first[:source], execution_binding: first[:reference])
    expect(replay[:vector_id]).to eq(first[:result][:vector_id])
    replacement = attempt(**slot, answer: 1)
    expect(replacement[:result]).to include(status: 'unassessed', reason: 'first_attempt_conflict')
    expect(spawned).to eq(count_after_first)
  end

  it 'withholds a score when a fixed vector is missing' do
    frozen_plan
    attempt(**plan[:order].first, answer: 0)
    expect(client.score_check_comparison(plan_id: frozen_plan.fetch(:plan_id))).to include(status: 'unassessed')
  end

  it 'rejects an origin permutation selected after blind scores were sealed' do
    populate
    score = client.score_check_comparison(plan_id: frozen_plan.fetch(:plan_id))
    wrong = client.decide_check_comparison(plan_id: frozen_plan.fetch(:plan_id), reveal: reveal(subject: 'arm-q'))
    expect(wrong).to include(status: 'unassessed', reason: 'origin_commitment_mismatch')
    expect(client.score_check_comparison(plan_id: frozen_plan.fetch(:plan_id))[:scorecard_id]).to eq(score[:scorecard_id])
  end

  it 'invalidates comparison blinding on an early origin disclosure' do
    frozen_plan
    expect(client.decide_check_comparison(plan_id: frozen_plan.fetch(:plan_id), reveal: reveal)).to include(
      status: 'unassessed', reason: 'early_origin_disclosure'
    )
    populate
    expect(client.score_check_comparison(plan_id: frozen_plan.fetch(:plan_id))).to include(status: 'unassessed')
  end

  it 'does not execute a changed trusted suite or accept its newly supplied outcomes' do
    frozen_plan
    target = plan[:cases].first.fetch(:spec_file).fetch(:path)
    File.open(target, 'a') { |file| file.write("\n# changed after freeze\n") }
    expect(attempt(**plan[:order].first, answer: 1)[:result]).to include(status: 'unassessed', reason: 'control_changed')
  end
  it 'returns a recorded decision terminally without re-grading it' do
    populate
    score = client.score_check_comparison(plan_id: frozen_plan.fetch(:plan_id))
    decision = client.decide_check_comparison(plan_id: frozen_plan.fetch(:plan_id), reveal: reveal)
    expect(decision).to include(status: 'win', terminal: false)

    replay = client.decide_check_comparison(plan_id: frozen_plan.fetch(:plan_id), reveal: reveal)
    expect(replay).to include(status: 'win', terminal: true, decision_id: decision[:decision_id],
                              record_sha256: decision[:record_sha256])
    expect(client.score_check_comparison(plan_id: frozen_plan.fetch(:plan_id))).to include(
      scorecard_id: score[:scorecard_id], terminal: true
    )
  end
end
