# frozen_string_literal: true

require 'time'
require 'legion/json/helper'
require 'legion/logging'
require 'legion/extensions/eval/helpers/comparison_codec'

module Legion
  module Extensions
    module Eval
      module Helpers
        class CheckComparisonPlan
          include Legion::JSON::Helper
          include Legion::Logging::Helper

          PLAN_KEYS = %i[arms cases common_pins comparison_id order origin_commitment_sha256 schema_version].freeze
          PANEL_KEYS = (PLAN_KEYS + [:minimum_lead]).sort.freeze
          CASE_KEYS = %i[case_id control_file mapping_file original_source_sha256 prelude_file prior_positive_check_ids
                         reset_sha256 shared_parent spec_file].freeze

          def initialize(reader:, evidence:, limits:, behavior: nil, **)
            @reader = reader
            @evidence = evidence
            @limits = limits
            @behavior = behavior
            @codec = Legion::Extensions::Eval::Helpers::ComparisonCodec
            valid = limits.is_a?(Hash) && %i[input_bytes max_arms max_cases].all? { |key| limits[key].is_a?(Integer) && limits[key].positive? }
            @codec.reject!(reason: :invalid_comparison_limits) unless valid && limits[:max_arms] >= 2
            @codec.reject!(reason: :native_execution_binding_required) unless reader.respond_to?(:call)
          end

          def file_bytes(reference:, **)
            unless reference in { path: String => path, sha256: String => checksum, **nil }
              @codec.reject!(reason: :invalid_control_reference)
            end
            @codec.reject!(reason: :invalid_control_reference) unless path.start_with?('/') && !path.include?("\0") && @codec.checksum?(value: checksum)
            bytes = File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
              @codec.reject!(reason: :invalid_control_file) unless file.stat.file? && file.stat.nlink == 1
              file.binmode.read(@limits[:input_bytes] + 1) || ''
            end
            @codec.reject!(reason: :control_changed) unless bytes && bytes.bytesize <= @limits[:input_bytes] && Digest::SHA256.hexdigest(bytes) == checksum
            bytes
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :read_comparison_control)
            @codec.reject!(reason: :invalid_control_file)
          end

          def prepare(plan:, **)
            return prepare_panel(plan: plan) if plan.is_a?(Hash) && plan[:schema_version] == 2

            @codec.reject!(reason: :invalid_plan) unless plan.is_a?(Hash) && plan.keys.sort_by(&:to_s) == PLAN_KEYS && plan[:schema_version] == 1
            encoded = @codec.encode(value: plan)
            @codec.reject!(reason: :input_too_large) if encoded.bytesize > @limits[:input_bytes]
            plan = json_load(encoded)
            arms, cases = plan.values_at(:arms, :cases)
            @codec.reject!(reason: :invalid_arms) unless valid_arms?(arms: arms)
            @codec.reject!(reason: :invalid_cases) unless valid_cases?(cases: cases)
            unless @codec.checksum?(value: plan[:origin_commitment_sha256]) && identifier?(value: plan[:comparison_id])
              @codec.reject!(reason: :invalid_origin_commitment)
            end
            @codec.reject!(reason: :invalid_common_pins) unless plan[:common_pins].is_a?(Hash)

            @codec.reject!(reason: :invalid_attempt_order) unless valid_order?(order: plan[:order], arms: arms, cases: cases)
            prepared = cases.map { |row| prepare_case(row: row, pins: plan[:common_pins]) }
            { input_digest: @codec.digest(value: plan), definition: plan, prepared_cases: prepared,
              frozen_at: Time.now.utc.iso8601(6), native_pid: ::Process.pid, reader_identity: reader_identity }
          end

          def prepare_panel(plan:, **)
            @codec.reject!(reason: :invalid_plan) unless plan.keys.sort_by(&:to_s) == PANEL_KEYS
            encoded = @codec.encode(value: plan)
            @codec.reject!(reason: :input_too_large) if encoded.bytesize > @limits[:input_bytes]
            plan = json_load(encoded)
            validate_panel!(plan: plan)
            { input_digest: @codec.digest(value: plan), definition: plan, prepared_cases: [],
              frozen_at: Time.now.utc.iso8601(6), native_pid: ::Process.pid, reader_identity: reader_identity }
          end

          def validate_panel!(plan:, **)
            arms, cases = plan.values_at(:arms, :cases)
            @codec.reject!(reason: :invalid_arms) unless valid_arms?(arms: arms)
            @codec.reject!(reason: :invalid_cases) unless valid_panel_cases?(cases: cases)
            @codec.reject!(reason: :invalid_attempt_order) unless valid_order?(order: plan[:order], arms: arms, cases: cases)
            @codec.reject!(reason: :invalid_origin_commitment) unless @codec.checksum?(value: plan[:origin_commitment_sha256]) &&
                                                                      identifier?(value: plan[:comparison_id])
            lead = plan[:minimum_lead]
            @codec.reject!(reason: :invalid_minimum_lead) unless lead.is_a?(Integer) && lead.positive? && lead <= cases.size
            validate_panel_pins!(pins: plan[:common_pins], arms: arms)
            validate_panel_definition!(pins: plan[:common_pins], cases: cases)
          end

          def valid_panel_cases?(cases:, **)
            cases.is_a?(Array) && cases.size.between?(1, @limits[:max_cases]) &&
              cases.all? { |row| row.is_a?(Hash) && identifier?(value: row[:case_id]) } &&
              cases.map { |row| row[:case_id] }.uniq.size == cases.size
          end

          def validate_panel_pins!(pins:, arms:, **)
            @codec.reject!(reason: :invalid_common_pins) unless pins.is_a?(Hash) && pins.keys.sort == %i[arm_commitments evaluator_ref]
            commitments = pins[:arm_commitments]
            @codec.reject!(reason: :invalid_arm_commitments) unless commitments.is_a?(Hash) && commitments.keys.map(&:to_s).sort == arms.sort
            commitments.each_value do |item|
              valid = item.is_a?(Hash) && item.keys.sort == %i[implementation_ref source_set_digest] &&
                      reference?(value: item[:implementation_ref]) && @codec.checksum?(value: item[:source_set_digest])
              @codec.reject!(reason: :invalid_arm_commitments) unless valid
            end
            @codec.reject!(reason: :invalid_evaluator_reference) unless reference?(value: pins[:evaluator_ref])
          end

          def validate_panel_definition!(pins:, cases:, **)
            frozen = @behavior.read(reference: pins[:evaluator_ref])
            definition = frozen[:payload] && frozen[:payload][:definition]
            valid = frozen[:digest] == pins[:evaluator_ref][:digest] && definition.is_a?(Hash) && definition[:schema_version] == 2 &&
                    @codec.encode(value: definition[:cases]) == @codec.encode(value: cases) && cases.size <= @limits[:max_cases]
            @codec.reject!(reason: :invalid_panel_definition) unless valid && frozen[:payload][:evidence_kind] == 'exec'
          end

          def reference?(value:, **)
            value.is_a?(Hash) && identifier?(value: value[:reference]) && @codec.checksum?(value: value[:digest])
          end

          def reader_identity(**)
            @codec.reject!(reason: :native_reader_identity_required) unless @reader.respond_to?(:call)
            location = @reader.respond_to?(:source_location) ? @reader.source_location : @reader.method(:call).source_location
            @codec.reject!(reason: :native_reader_identity_required) unless location.is_a?(Array) && location.first.is_a?(String) && File.file?(location.first)
            { type: @reader.class.name, source_sha256: Digest::SHA256.file(location.first).hexdigest }
          end

          def authenticate(reference:, expectation:, **)
            proof = @reader.call(reference: reference, expectation: expectation)
            @codec.reject!(reason: :native_execution_binding_required) unless proof.is_a?(Hash)
            expectation.each do |key, value|
              next if key == :not_before

              @codec.reject!(reason: :execution_binding_mismatch) unless @codec.canonical(value: proof[key]) == @codec.canonical(value: value)
            end
            proof
          end

          def valid_arms?(arms:, **)
            arms.is_a?(Array) && arms.size.between?(2, @limits[:max_arms]) && arms.uniq.size == arms.size &&
              arms.all? { |id| identifier?(value: id) }
          end

          def valid_cases?(cases:, **)
            return false unless cases.is_a?(Array) && cases.size.between?(1, @limits[:max_cases])
            return false unless cases.all? { |row| row.is_a?(Hash) && row.keys.sort_by(&:to_s) == CASE_KEYS && identifier?(value: row[:case_id]) }

            cases.map { |row| row[:case_id] }.uniq.size == cases.size
          end

          def valid_order?(order:, arms:, cases:, **)
            return false unless order.is_a?(Array)
            return false unless order.all? do |row|
              row.is_a?(Hash) && row.keys.sort_by(&:to_s) == %i[arm_id case_id] &&
              identifier?(value: row[:arm_id]) && identifier?(value: row[:case_id])
            end

            expected = cases.flat_map { |row| arms.map { |arm| [arm, row[:case_id]] } }.sort
            order.map { |row| row.values_at(:arm_id, :case_id) }.sort == expected
          end

          def control_documents(row:, **)
            files = %i[spec_file prelude_file mapping_file control_file].to_h { |key| [key, file_bytes(reference: row[key])] }
            @codec.reject!(reason: :empty_specification) if files[:spec_file].strip.empty?
            mapping = json_load(files[:mapping_file])
            control = json_load(files[:control_file])
            unless mapping.is_a?(Hash) && mapping.keys == [:required_checks] && mapping[:required_checks].is_a?(Array) &&
                   !mapping[:required_checks].empty?
              @codec.reject!(reason: :invalid_check_mapping)
            end
            required = control.is_a?(Hash) && control[:required_examples]
            unless control.is_a?(Hash) && control.keys == [:required_examples] &&
                   required.is_a?(Integer) && required.positive? && required == mapping[:required_checks].size
              @codec.reject!(reason: :invalid_control_count)
            end
            { mapping: mapping[:required_checks], spec_sha256: row[:spec_file][:sha256] }
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :read_comparison_documents)
            @codec.reject!(reason: :invalid_control_document)
          end

          def prepare_case(row:, pins:, **)
            @codec.reject!(reason: :invalid_case) unless row.is_a?(Hash) && identifier?(value: row[:case_id])
            unless @codec.checksum?(value: row[:original_source_sha256]) && @codec.checksum?(value: row[:reset_sha256])
              @codec.reject!(reason: :invalid_case_identity)
            end
            documents = control_documents(row: row)
            @codec.reject!(reason: :invalid_parent_reference) if row[:shared_parent].nil? || row[:shared_parent] == false
            proof = authenticate(reference: row[:shared_parent], expectation: {
                                   case_id: row[:case_id], raw_source_sha256: row[:original_source_sha256],
                                   reset_sha256: row[:reset_sha256], common_pins: pins
                                 })
            baseline = @evidence.validate_execution(execution: proof[:execution], mapping: documents[:mapping], spec_sha256: documents[:spec_sha256])
            @codec.reject!(reason: :baseline_unassessed) unless baseline[:assessment_status] == 'assessed'
            positives = baseline[:checks].select { |check| check[:status] == 'passed' }.map { |check| check[:id] }.sort
            declared = row[:prior_positive_check_ids]
            valid = declared.is_a?(Array) && declared.all?(String) && declared.uniq.size == declared.size && declared.sort == positives
            @codec.reject!(reason: :prior_positive_mismatch) unless valid
            @codec.reject!(reason: :invalid_parent_binding) unless @codec.checksum?(value: proof[:record_sha256])
            { case_id: row[:case_id], mapping: documents[:mapping], baseline_checks: baseline[:checks],
              parent_record_sha256: proof[:record_sha256], native_evaluation_json: baseline[:native_evaluation_json] }
          end

          def identifier?(value:, **)
            value.is_a?(String) && value.match?(/\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}\z/)
          end
        end
      end
    end
  end
end
