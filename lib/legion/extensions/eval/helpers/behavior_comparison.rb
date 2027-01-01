# frozen_string_literal: true

require 'legion/logging/helper'
require 'legion/extensions/eval/helpers/comparison_codec'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Compares supplied JSON data. This owner never executes a producer.
        module BehaviorComparison
          extend self
          include Legion::Logging::Helper

          BOOLEAN_VALUES = [true, false].freeze
          COMPARATORS = %w[exact_object exact_set invariant_pair].freeze

          def evaluate(definition:, observations:, expected:, **)
            validate_definition!(definition: definition)
            validate_observations!(definition: definition, observations: observations)
            if expected.is_a?(Hash)
              reject!(reason: :duplicate_expected_case) unless expected.keys.map(&:to_s).uniq.size == expected.size
              expected = expected.transform_keys(&:to_s)
            end
            reject!(reason: :missing_expected_data) unless expected.is_a?(Hash) && expected.keys.sort == definition[:cases].map { |row| row[:case_id] }.sort

            outcomes = definition[:cases].to_h do |row|
              actual = observations.select { |item| item[:case_id] == row[:case_id] }
              values = expected.fetch(row[:case_id])
              [row[:case_id], case_outcome(row: row, observations: actual, expected: values)]
            end
            assessment(definition: definition, outcomes: outcomes, observations: observations)
          rescue Legion::Extensions::Eval::Helpers::CheckComparisonError => e
            handle_exception(e, level: :warn, operation: :compare_behavior)
            unassessed(reason: e.reason)
          end

          def validate_definition!(definition:, **)
            reject!(reason: :unsupported_schema) unless definition.is_a?(Hash) && definition[:schema_version] == 2
            cases = definition[:cases]
            obligations = definition[:obligations]
            ids = validate_cases!(cases: cases)
            checks = validate_obligations!(obligations: obligations, case_ids: ids)
            reject!(reason: :invalid_protected_checks) unless check_list?(value: definition[:protected_check_ids], allowed: checks)
            cases.each { |row| validate_case!(row: row, obligations: obligations) }
            true
          end

          def validate_cases!(cases:, **)
            reject!(reason: :invalid_cases) unless cases.is_a?(Array) && cases.any? && cases.all?(Hash)
            ids = cases.map { |row| row[:case_id] }
            reject!(reason: :invalid_cases) unless ids.all? { |id| identifier?(value: id) } && ids.uniq == ids
            ids
          end

          def validate_obligations!(obligations:, case_ids:, **)
            reject!(reason: :invalid_obligations) unless obligations.is_a?(Array) && obligations.any? && obligations.all?(Hash)
            checks = obligations.map { |row| row[:id] }
            valid = checks.all? { |id| identifier?(value: id) } && checks.uniq == checks &&
                    obligations.all? { |row| case_ids.include?(row[:case_id]) && BOOLEAN_VALUES.include?(row[:required]) }
            reject!(reason: :invalid_obligations) unless valid && case_ids.all? { |id| obligations.any? { |row| row[:case_id] == id } }
            checks
          end

          def validate_case!(row:, obligations:, **)
            comparator = row[:comparator]
            reject!(reason: :unknown_comparator) unless comparator.is_a?(Hash) && COMPARATORS.include?(comparator[:type])
            inputs = row[:public_input_refs]
            count = comparator[:type] == 'invariant_pair' ? 2 : 1
            reject!(reason: :invalid_public_inputs) unless inputs.is_a?(Array) && inputs.size == count && inputs.uniq.size == count
            checks = obligations.select { |check| check[:case_id] == row[:case_id] }.map { |check| check[:id] }
            reject!(reason: :invalid_prior_checks) unless check_list?(value: row[:prior_positive_check_ids], allowed: checks)
          end

          def validate_observations!(definition:, observations:, **)
            reject!(reason: :missing_observations) unless observations.is_a?(Array) && observations.all?(Hash)
            expected = definition[:cases].flat_map { |row| row[:public_input_refs].map { |input| [row[:case_id], input] } }
            actual = observations.map { |row| [row[:case_id], row[:public_input_ref]] }
            reject!(reason: :observation_binding_mismatch) unless actual == expected
            identities = observations.map { |row| observation_identity(row: row) }
            reject!(reason: :invalid_observation_identity) unless identities.all? && identities.uniq == identities
            reject!(reason: :mixed_observation_kinds) unless observations.map { |row| row.key?(:execution_ref) }.uniq.size == 1
            reject!(reason: :missing_output) unless observations.all? { |row| row.key?(:output) }
          end

          def observation_identity(row:, **)
            return if row.key?(:execution_ref) == row.key?(:observation_ref)

            identity = row[:execution_ref] || row[:observation_ref]
            if identifier?(value: identity) || (identity.is_a?(Hash) && identifier?(value: identity[:reference]) && checksum?(value: identity[:digest]))
              identity
            end
          end

          def compare_case(row:, observations:, expected:, **)
            reject!(reason: :missing_expected_data) unless expected.is_a?(Array) && expected.size == observations.size
            wanted = expected.map { |value| json_value(value: value) }
            actual = observations.map { |item| json_value(value: item[:output]) }
            comparator = row[:comparator]
            matched = if comparator[:type] == 'exact_set'
                        reject!(reason: :invalid_expected_data) unless exact_set?(value: wanted.first)
                        exact_set?(value: actual.first) && actual.first.sort == wanted.first.sort
                      else
                        compare_objects(actual: actual, wanted: wanted, comparator: comparator)
                      end
            matched ? 'passed' : 'failed'
          end

          def compare_objects(actual:, wanted:, comparator:, **)
            wanted.each { |value| signed_zero_equal?(left: value, right: value, comparator: comparator) }
            paired = comparator[:type] == 'invariant_pair'
            reject!(reason: :invalid_expected_relation) if paired && !relation_matches?(values: wanted, relation: comparator[:relation])
            equal = actual.zip(wanted).all? do |left, right|
              exact_object?(left: left, right: right) && signed_zero_equal?(left: left, right: right, comparator: comparator)
            end
            equal && (!paired || relation_matches?(values: actual, relation: comparator[:relation]))
          end

          def case_outcome(row:, observations:, expected:, **)
            compare_case(row: row, observations: observations, expected: expected)
          rescue Legion::Extensions::Eval::Helpers::CheckComparisonError => e
            handle_exception(e, level: :warn, operation: :compare_behavior_case, case_id: row[:case_id])
            'unknown'
          end

          def exact_object?(left:, right:, **)
            return false unless left.instance_of?(right.class)

            case left
            when Hash then left.keys.sort == right.keys.sort && left.all? { |key, value| exact_object?(left: value, right: right.fetch(key)) }
            when Array then left.size == right.size && left.zip(right).all? { |first, last| exact_object?(left: first, right: last) }
            else left == right
            end
          end

          def exact_set?(value:, **)
            value.is_a?(Array) && value.all? { |item| item.is_a?(String) && !item.strip.empty? } && value.uniq == value
          end

          def signed_zero_equal?(left:, right:, comparator:, **)
            pointers = comparator.fetch(:signed_zero_pointers, [])
            reject!(reason: :invalid_sign_constraints) unless pointers.is_a?(Array) && pointers.uniq == pointers
            pointers.all? do |location|
              actual = pointer(value: left, location: location)
              expected = pointer(value: right, location: location)
              next true unless actual.is_a?(Float) && expected.is_a?(Float) && actual.zero? && expected.zero?

              (1.0 / actual).negative? == (1.0 / expected).negative?
            end
          end

          def relation_matches?(values:, relation:, **)
            reject!(reason: :unknown_relation) unless relation.is_a?(Hash)
            left = pointer(value: values.fetch(0), location: relation[:left])
            right = pointer(value: values.fetch(1), location: relation[:right])
            case relation[:operator]
            when 'equal' then exact_object?(left: left, right: right)
            when 'set_equal' then exact_set?(value: left) && exact_set?(value: right) && left.sort == right.sort
            when 'numeric_affine'
              multiplier = relation[:multiplier]
              offset = relation[:offset]
              numbers = [left, right, multiplier, offset]
              reject!(reason: :invalid_numeric_relation) unless numbers.all? { |number| finite_numeric?(value: number) }
              calculated = (left * multiplier) + offset
              finite_numeric?(value: calculated) && right == calculated
            else reject!(reason: :unknown_relation)
            end
          end

          def finite_numeric?(value:, **)
            value.is_a?(Integer) || (value.is_a?(Float) && value.finite?)
          end

          def pointer(value:, location:, **)
            reject!(reason: :invalid_json_pointer) unless location.is_a?(String) && (location.empty? || location.start_with?('/'))
            return value if location.empty?

            location.split('/', -1).drop(1).each do |segment|
              reject!(reason: :invalid_json_pointer) if segment.match?(/~(?![01])/)
              key = segment.gsub('~1', '/').gsub('~0', '~')
              value = case value
                      when Hash
                        reject!(reason: :missing_json_pointer) unless value.key?(key)
                        value.fetch(key)
                      when Array
                        reject!(reason: :invalid_json_pointer) unless key.match?(/\A(?:0|[1-9][0-9]*)\z/) && key.to_i < value.size
                        value.fetch(key.to_i)
                      else reject!(reason: :missing_json_pointer)
                      end
            end
            value
          end

          def assessment(definition:, outcomes:, observations:, **)
            checks = definition[:obligations].map { |row| { id: row[:id], status: outcomes.fetch(row[:case_id]) } }
            prior = definition[:cases].flat_map { |row| row[:prior_positive_check_ids] }
            passed = checks.select { |check| check[:status] == 'passed' }.map { |check| check[:id] }
            failed = checks.select { |check| check[:status] == 'failed' }.map { |check| check[:id] }
            unknown = checks.select { |check| check[:status] == 'unknown' }.map { |check| check[:id] }
            mandatory = definition[:obligations].select { |row| row[:required] }.map { |row| row[:id] }
            lost = prior & failed
            protected_loss = lost & definition[:protected_check_ids]
            verdict, reason = verdict_for(unknown: unknown, protected_loss: protected_loss, mandatory_failed: mandatory.intersect?(failed))
            { assessment_status: unknown.empty? ? 'assessed' : 'unassessed', verdict: verdict, checks: checks,
              gained: passed - prior, lost: lost, retained: prior & passed, unknown: unknown,
              execution_refs: observations.filter_map { |row| row[:execution_ref] }, reason: reason }
          end

          def verdict_for(unknown:, protected_loss:, mandatory_failed:, **)
            return %w[unassessed incomplete_evidence] if unknown.any?
            return %w[fail protected_regression] if protected_loss.any?
            return %w[fail mandatory_check_failed] if mandatory_failed

            ['pass', nil]
          end

          def unassessed(reason:, **)
            { assessment_status: 'unassessed', verdict: 'unassessed', checks: [], gained: [], lost: [], retained: [], unknown: [], execution_refs: [],
reason: reason }
          end

          def json_value(value:, **)
            case value
            when Hash then json_object(value: value)
            when Array then value.map { |item| json_value(value: item) }
            when String
              reject!(reason: :invalid_json_value) unless value.valid_encoding? && (value.encoding == Encoding::UTF_8 || value.ascii_only?)
              value
            when Float
              reject!(reason: :invalid_json_value) unless value.finite?
              value
            when Integer, TrueClass, FalseClass, NilClass then value
            else reject!(reason: :invalid_json_value)
            end
          end

          def json_object(value:, **)
            value.each_with_object({}) do |(key, item), result|
              reject!(reason: :invalid_json_value) unless key.is_a?(String) || key.is_a?(Symbol)
              name = key.to_s
              reject!(reason: :invalid_json_value) unless name.valid_encoding? && !result.key?(name)
              result[name] = json_value(value: item)
            end
          end

          def checksum?(value:, **)
            Legion::Extensions::Eval::Helpers::ComparisonCodec.checksum?(value: value)
          end

          def reject!(reason:, **)
            Legion::Extensions::Eval::Helpers::ComparisonCodec.reject!(reason: reason)
          end

          def identifier?(value:, **)
            value.is_a?(String) && value.valid_encoding? && value.bytesize.between?(1, 255) && !value.include?("\0")
          end

          def check_list?(value:, allowed:, **)
            value.is_a?(Array) && value.uniq == value && (value - allowed).empty?
          end
        end
      end
    end
  end
end
