# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/helpers/behavior_comparison'

RSpec.describe Legion::Extensions::Eval::Helpers::BehaviorComparison do
  def definition(comparator: { type: 'exact_object' }, inputs: %w[input-one])
    {
      schema_version: 2, obligations: [{ id: 'observed-behavior', case_id: 'unseen-case', required: true }],
      protected_check_ids: [],
      cases: [{ case_id: 'unseen-case', comparator: comparator, public_input_refs: inputs, prior_positive_check_ids: [] }]
    }
  end

  def observation(output:, input: 'input-one', execution: 'execution-one')
    { case_id: 'unseen-case', public_input_ref: input, execution_ref: execution, output: output }
  end

  def compare(actual:, expected:, contract: definition)
    described_class.evaluate(definition: contract, observations: actual, expected: { 'unseen-case' => expected })
  end

  it 'compares an independently supplied unseen shape without selecting an algorithm from its names' do
    expected = { 'café/card' => { 'quote~mark' => 'a"b', 'ready' => true }, 'items' => [1, 2.0] }
    actual = { 'items' => [1, 2.0], 'café/card' => { 'ready' => true, 'quote~mark' => 'a"b' } }
    expect(compare(actual: [observation(output: actual)], expected: [expected])).to include(
      assessment_status: 'assessed', verdict: 'pass', checks: [{ id: 'observed-behavior', status: 'passed' }]
    )
    expect(compare(actual: [observation(output: actual.merge('items' => [1.0, 2]))], expected: [expected])).to include(verdict: 'fail')
  end

  it 'keeps complete wrong values distinct from missing or malformed evidence' do
    [false, { 'answer' => 'true' }, { 'answer' => true, 'extra' => 1 }, []].each do |wrong|
      expect(compare(actual: [observation(output: wrong)], expected: [{ 'answer' => true }])).to include(
        assessment_status: 'assessed', verdict: 'fail'
      )
    end
    [[], [observation(output: true, input: 'switched')], [observation(output: Object.new)]].each do |incomplete|
      expect(compare(actual: incomplete, expected: [true])).to include(assessment_status: 'unassessed', verdict: 'unassessed')
    end
  end

  it 'retains explicitly expected false, nil, zero and empty text as actual observed values' do
    [false, nil, 0, ''].each do |value|
      expect(compare(actual: [observation(output: value)], expected: [value])).to include(verdict: 'pass')
    end
    expect(compare(actual: [observation(output: nil).except(:output)], expected: [nil])).to include(verdict: 'unassessed')
  end

  it 'compares complete sets and fails a plausible fixed union, omitted member or duplicate' do
    contract = definition(comparator: { type: 'exact_set' })
    expect(compare(actual: [observation(output: %w[longitude owner])], expected: [%w[owner longitude]], contract: contract)).to include(verdict: 'pass')
    [%w[owner], %w[owner longitude latitude], %w[owner longitude owner], ['owner', ' ']].each do |wrong|
      expect(compare(actual: [observation(output: wrong)], expected: [%w[owner longitude]], contract: contract)).to include(verdict: 'fail')
    end
  end

  it 'requires complete individual outputs and a relation from distinct ordered executions' do
    contract = definition(
      comparator: { type: 'invariant_pair', relation: { operator: 'numeric_affine', left: '/value', right: '/value', multiplier: 2, offset: 1 } },
      inputs:     %w[input-one input-two]
    )
    pair = [observation(output: { value: 3 }), observation(output: { value: 7 }, input: 'input-two', execution: 'execution-two')]
    expect(compare(actual: pair, expected: [{ value: 3 }, { value: 7 }], contract: contract)).to include(verdict: 'pass')
    expect(compare(actual: pair.first(1), expected: [{ value: 3 }, { value: 7 }], contract: contract)).to include(verdict: 'unassessed')
    duplicate = [pair.first, pair.last.merge(execution_ref: 'execution-one')]
    expect(compare(actual: duplicate, expected: [{ value: 3 }, { value: 7 }], contract: contract)).to include(verdict: 'unassessed')
    fixed = [pair.first, pair.last.merge(output: { value: 3 })]
    expect(compare(actual: fixed, expected: [{ value: 3 }, { value: 7 }], contract: contract)).to include(verdict: 'fail')
    wrong_shape = [pair.first, pair.last.merge(output: { other: 7 })]
    expect(compare(actual: wrong_shape, expected: [{ value: 3 }, { value: 7 }], contract: contract)).to include(verdict: 'fail')
    contract[:cases].first[:comparator][:relation][:offset] = 0
    expect(compare(actual: pair, expected: [{ value: 3 }, { value: 7 }], contract: contract)).to include(verdict: 'unassessed')
  end

  it 'uses escaped JSON pointers and explicit zero sign without executable relations' do
    contract = definition(comparator: { type: 'exact_object', signed_zero_pointers: ['/a~1b/~0balance'] })
    expected = [{ 'a/b' => { '~balance' => -0.0 } }]
    expect(compare(actual: [observation(output: expected.first)], expected: expected, contract: contract)).to include(verdict: 'pass')
    expect(compare(actual: [observation(output: { 'a/b' => { '~balance' => 0.0 } })], expected: expected, contract: contract)).to include(verdict: 'fail')
    contract[:cases].first[:comparator][:signed_zero_pointers] = ['/missing']
    expect(compare(actual: [observation(output: expected.first)], expected: expected, contract: contract)).to include(verdict: 'unassessed')
    contract[:cases].first[:comparator] = { type: 'run_expression', expression: 'true' }
    expect(compare(actual: [observation(output: true)], expected: [true], contract: contract)).to include(verdict: 'unassessed')
  end

  it 'retains failed and protected checks and never passes an empty or duplicated obligation list' do
    contract = definition
    contract[:cases].first[:prior_positive_check_ids] = ['observed-behavior']
    contract[:protected_check_ids] = ['observed-behavior']
    result = compare(actual: [observation(output: false)], expected: [true], contract: contract)
    expect(result).to include(verdict: 'fail', lost: ['observed-behavior'], gained: [], retained: [], unknown: [])
    expect(result[:checks]).to eq([{ id: 'observed-behavior', status: 'failed' }])
    contract[:obligations] = []
    expect(compare(actual: [observation(output: true)], expected: [true], contract: contract)).to include(verdict: 'unassessed')
    contract[:obligations] = [{ id: 'duplicated', case_id: 'unseen-case' }] * 2
    expect(compare(actual: [observation(output: true)], expected: [true], contract: contract)).to include(verdict: 'unassessed')
  end

  it 'compares equal and set-equal projections without coercing false or nil' do
    %w[equal set_equal].each do |operator|
      value = operator == 'equal' ? { 'ready' => false, 'value' => nil } : %w[north east]
      contract = definition(
        comparator: { type: 'invariant_pair', relation: { operator: operator, left: '/items', right: '/items' } },
        inputs:     %w[input-one input-two]
      )
      output = { items: value }
      pair = [observation(output: output), observation(output: output, input: 'input-two', execution: 'execution-two')]
      expect(compare(actual: pair, expected: [output, output], contract: contract)).to include(verdict: 'pass')
      contract[:cases].first[:comparator][:relation][:left] = '/__missing__'
      expect(compare(actual: pair, expected: [output, output], contract: contract)).to include(verdict: 'unassessed')
    end
  end

  it 'keeps the same calculation when only the case or component spelling changes' do
    %w[unseen-field loader-case timer-case ordinary-card].each do |name|
      contract = definition
      contract[:cases].first[:case_id] = name
      contract[:obligations].first[:case_id] = name
      good = observation(output: { 'unfamiliar' => nil }).merge(case_id: name)
      expected = { name => [{ 'unfamiliar' => nil }] }
      expect(described_class.evaluate(definition: contract, observations: [good], expected: expected)).to include(verdict: 'pass')
      expect(described_class.evaluate(definition: contract, observations: [good.merge(output: {})], expected: expected)).to include(verdict: 'fail')
    end
  end

  it 'does not normalize extra observations, duplicate JSON keys or nonfinite values into evidence' do
    duplicate = [observation(output: true), observation(output: true, execution: 'another-start')]
    expect(compare(actual: duplicate, expected: [true])).to include(verdict: 'unassessed')
    [{ a: 1, 'a' => 1 }, Float::NAN, Float::INFINITY].each do |invalid|
      expect(compare(actual: [observation(output: invalid)], expected: [true])).to include(verdict: 'unassessed')
    end
    expect(compare(actual: [observation(output: true)], expected: [])).to include(verdict: 'unassessed')
  end
end
