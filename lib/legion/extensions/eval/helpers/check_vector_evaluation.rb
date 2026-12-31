# frozen_string_literal: true

require 'digest/sha2'
require 'legion/json/helper'
require 'legion/logging'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Candidate assessment is one real native evaluation. Existing baseline
        # execution is validated only after the host authenticates its receipt.
        class CheckVectorEvaluation
          include Legion::JSON::Helper
          include Legion::Logging::Helper

          COUNT_KEYS = %i[errors examples failures passed pending].freeze
          MAPPING_KEYS = %i[check_id native_rspec_id opaque_example_id].freeze
          STATUSES = %w[passed failed].freeze

          def initialize(evaluator:, **)
            @evaluator = evaluator
          end

          def evaluate(source:, prelude:, spec_code:, mapping:, spec_sha256:, input_bytes:, **)
            inputs = evaluation_inputs(source: source, prelude: prelude, spec_code: spec_code,
                                       spec_sha256: spec_sha256, input_bytes: input_bytes)
            return unassessed(reason: inputs[:error], spec_sha256: spec_sha256) if inputs[:error]
            return unassessed(reason: 'invalid_check_mapping', spec_sha256: spec_sha256) unless valid_mapping?(mapping: mapping, spec_sha256: spec_sha256)

            execution = @evaluator.evaluate_behavior(code: inputs[:code], spec_code: spec_code)
            validate_execution(execution: execution, mapping: mapping, spec_sha256: spec_sha256,
                               code_sha256: inputs[:assembly_sha256]).merge(inputs.except(:code))
          rescue NameError, TypeError, ArgumentError, FrozenError => e
            raise e
          rescue StandardError => e
            handle_exception(e, level: :warn, operation: :evaluate_check_vector)
            unassessed(reason: 'native_evaluation_error', spec_sha256: spec_sha256)
          end

          def validate_execution(execution:, mapping:, spec_sha256:, code_sha256: nil, **)
            native_json = json_dump(execution)
            unless valid_mapping?(mapping: mapping, spec_sha256: spec_sha256)
              return unassessed(reason: 'invalid_check_mapping', spec_sha256: spec_sha256, native_json: native_json)
            end

            stages = execution.is_a?(Hash) && execution[:stages]
            stage = stages.is_a?(Hash) && stages[:specs]
            evidence = stage.is_a?(Hash) && stage[:evidence]
            unless valid_execution?(execution: execution, stage: stage, evidence: evidence, spec_sha256: spec_sha256,
                                    code_sha256: code_sha256)
              return unassessed(reason: 'invalid_native_execution', spec_sha256: spec_sha256, native_json: native_json)
            end

            statuses = native_statuses(evidence: evidence, mapping: mapping)
            return unassessed(reason: 'incomplete_native_checks', spec_sha256: spec_sha256, native_json: native_json) unless statuses

            { assessment_status: 'assessed', checks: mapping.map { |row| { id: row[:check_id], status: statuses.fetch(row[:opaque_example_id]) } },
              spec_sha256: spec_sha256, native_evaluation_json: native_json }
          rescue NameError, TypeError, ArgumentError, FrozenError => e
            raise e
          rescue StandardError => e
            handle_exception(e, level: :warn, operation: :validate_check_vector)
            unassessed(reason: 'invalid_native_execution', spec_sha256: spec_sha256)
          end

          def evaluation_inputs(source:, prelude:, spec_code:, spec_sha256:, input_bytes:, **)
            return { error: 'invalid_comparison_input' } unless input_bytes.is_a?(Integer) && input_bytes.positive?
            return { error: 'invalid_comparison_input' } unless valid_text?(source) && !source.strip.empty? && valid_text?(prelude) &&
                                                                valid_text?(spec_code) && !spec_code.strip.empty?
            return { error: 'spec_digest_mismatch' } unless checksum?(spec_sha256) && sha(spec_code) == spec_sha256

            code = "#{prelude}\n#{source}"
            return { error: 'input_too_large' } if code.bytesize + spec_code.bytesize > input_bytes

            { code: code, raw_source_sha256: sha(source), assembly_sha256: sha(code) }
          end

          def valid_text?(value)
            value.is_a?(String) && value.valid_encoding? && !value.include?("\0")
          end

          def valid_mapping?(mapping:, spec_sha256:, **)
            return false unless checksum?(spec_sha256) && mapping.is_a?(Array) && !mapping.empty?
            return false unless mapping.all? { |row| valid_mapping_row?(row: row, spec_sha256: spec_sha256) }

            MAPPING_KEYS.all? { |key| mapping.map { |row| row[key] }.uniq.size == mapping.size }
          end

          def valid_mapping_row?(row:, spec_sha256:, **)
            return false unless row.is_a?(Hash) && row.keys.sort_by(&:to_s) == MAPPING_KEYS
            return false unless %i[check_id native_rspec_id].all? { |key| valid_text?(row[key]) && !row[key].empty? }

            checksum?(row[:opaque_example_id]) && row[:opaque_example_id] == sha(json_dump([spec_sha256, row[:native_rspec_id]]))
          end

          def valid_execution?(execution:, stage:, evidence:, spec_sha256:, code_sha256:, **)
            return false unless execution.is_a?(Hash) && stage.is_a?(Hash) && evidence.is_a?(Hash)
            return false unless successful_stage?(execution: execution, name: :syntax) && successful_stage?(execution: execution, name: :security)
            return false unless valid_evidence?(evidence: evidence, spec_sha256: spec_sha256, code_sha256: code_sha256)

            counts = evidence[:counts]
            return false unless valid_counts?(counts: counts)

            consistent_outcome?(execution: execution, stage: stage, evidence: evidence, counts: counts)
          end

          def valid_evidence?(evidence:, spec_sha256:, code_sha256:, **)
            return false unless evidence[:pid].is_a?(Integer) && evidence[:pid].positive?
            return false unless %i[code_sha256 spec_sha256 report_sha256 evidence_sha256].all? { |key| checksum?(evidence[key]) }
            return false unless evidence[:spec_sha256] == spec_sha256 && (!code_sha256 || evidence[:code_sha256] == code_sha256)

            evidence[:evidence_sha256] == sha(json_dump(evidence.except(:evidence_sha256)))
          end

          def consistent_outcome?(execution:, stage:, evidence:, counts:, **)
            passed = counts[:failures].zero?
            expected_exit = passed ? 0 : 1
            stage[:passed] == passed && execution[:passed] == passed && stage[:exit_code] == expected_exit && evidence[:exit_code] == expected_exit
          end

          def successful_stage?(execution:, name:, **)
            stages = execution[:stages]
            stage = stages.is_a?(Hash) && stages[name]
            stage.is_a?(Hash) && stage[:passed] == true
          end

          def valid_counts?(counts:, **)
            counts.is_a?(Hash) && counts.keys.sort_by(&:to_s) == COUNT_KEYS && counts.values.all? { |value| value.is_a?(Integer) && value >= 0 } &&
              counts[:examples].positive? && counts[:pending].zero? && counts[:errors].zero? &&
              counts[:examples] == counts[:passed] + counts[:failures]
          end

          def native_statuses(evidence:, mapping:, **)
            rows = evidence[:examples]
            return unless rows.is_a?(Array) && rows.size == evidence[:counts][:examples]
            return unless rows.all? { |row| valid_native_row?(row: row) }

            ids = rows.map { |row| row[:id] }
            return unless ids.uniq.size == rows.size && ids.sort == mapping.map { |row| row[:opaque_example_id] }.sort
            return unless rows.count { |row| row[:status] == 'passed' } == evidence[:counts][:passed] &&
                          rows.count { |row| row[:status] == 'failed' } == evidence[:counts][:failures]
            return unless expectation_failures?(evidence: evidence, rows: rows)

            rows.to_h { |row| [row[:id], row[:status]] }
          end

          def expectation_failures?(evidence:, rows:, **)
            failed = rows.filter_map { |row| row[:id] if row[:status] == 'failed' }
            return failed.empty? unless evidence.key?(:expectation_failures)

            proven = evidence[:expectation_failures]
            proven.is_a?(Array) && proven.all? { |id| checksum?(id) } && proven.uniq.size == proven.size && proven.sort == failed.sort
          end

          def valid_native_row?(row:, **)
            row.is_a?(Hash) && row.keys.sort_by(&:to_s) == %i[id status] && checksum?(row[:id]) && STATUSES.include?(row[:status])
          end

          def unassessed(reason:, spec_sha256:, native_json: nil, **)
            { assessment_status: 'unassessed', checks: [], reason: reason,
              spec_sha256: spec_sha256, native_evaluation_json: native_json }
          end

          def checksum?(value) = value.is_a?(String) && value.match?(/\A[a-f0-9]{64}\z/)
          def sha(value) = Digest::SHA256.hexdigest(value)
        end
      end
    end
  end
end
