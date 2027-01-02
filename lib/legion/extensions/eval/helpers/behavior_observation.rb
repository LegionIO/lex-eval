# frozen_string_literal: true

require 'base64'
require 'digest/sha2'
require 'legion/json/helper'
require 'legion/logging/helper'
require 'legion/extensions/eval/helpers/behavior_comparison'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Reads native receipt data only; no process or prediction is invoked.
        class BehaviorObservation
          include Legion::Logging::Helper
          include Legion::JSON::Helper

          def initialize(implementation:, implementation_ref:, kind:, **)
            @implementation = implementation
            @implementation_ref = implementation_ref
            @kind = kind
            @comparison = Legion::Extensions::Eval::Helpers::BehaviorComparison
          end

          def project(record:, definition:, public_input_ref:, reference:, **)
            case @kind
            when 'exec' then execution(record: record, definition: definition, public_input_ref: public_input_ref)
            when 'external_prediction' then prediction(record: record, definition: definition, public_input_ref: public_input_ref, reference: reference)
            else @comparison.reject!(reason: :unsupported_observation_kind)
            end
          end

          def execution(record:, definition:, public_input_ref:, **)
            load_exec_schema!
            observed, actual = execution_record(record: record)
            source = manifest_source
            validate_invocation!(observed: observed, actual: actual, source: source, public_input_ref: public_input_ref)
            verify_output!(observed: observed, execution: actual)
            { case_id: definition[:case_id], public_input_ref: public_input_ref, execution_ref: actual[:start_id], output: observed[:output] }
          end

          def load_exec_schema!(**)
            producer = Gem.loaded_specs['lex-exec']
            @comparison.reject!(reason: :exec_receipts_unavailable) unless producer && producer.version >= Gem::Version.new('0.1.25')
            require 'legion/extensions/exec/helpers/source_manifest'
            require 'legion/extensions/exec/helpers/strict_json'

            valid = %i[manifest runtime limits execution_limits].all? { |key| @implementation[key].is_a?(Hash) }
            @comparison.reject!(reason: :implementation_binding_mismatch) unless valid
            valid = %i[max_files source_bytes input_bytes timeout_seconds output_bytes].all? do |key|
              @implementation[:limits][key].is_a?(Integer) && @implementation[:limits][key].positive?
            end
            @comparison.reject!(reason: :invalid_execution_limits) unless valid && %w[ruby python].include?(@implementation[:runtime][:adapter])
            @comparison.reject!(reason: :invalid_runtime_identity) unless runtime_identity?(runtime: @implementation[:runtime])
            required = %i[timeout_seconds output_bytes stderr_bytes cpu_seconds file_bytes]
            valid = required.all? { |key| @implementation[:execution_limits][key].is_a?(Integer) && @implementation[:execution_limits][key].positive? }
            @comparison.reject!(reason: :invalid_execution_limits) unless valid
          end

          def runtime_identity?(runtime:, **)
            roots = runtime[:read_roots]
            runtime[:executable].is_a?(String) && runtime[:executable].start_with?('/') &&
              @comparison.checksum?(value: runtime[:executable_sha256]) && @comparison.identifier?(value: runtime[:version]) &&
              roots.is_a?(Array) && roots.any? && roots.all? { |root| root.is_a?(String) && root.start_with?('/') } && roots.uniq.sort == roots
          end

          def execution_record(record:, **)
            result = record[:value]
            @comparison.reject!(reason: :invalid_execution_receipt) unless result.is_a?(Hash) && result[:success] == true && result[:status].to_s == 'observed'
            observed = result[:observation]
            actual = result[:execution]
            valid = observed.is_a?(Hash) && actual.is_a?(Hash) && observed[:execution] == actual && observed[:schema_version] == 1 &&
                    terminal_execution?(actual: actual) &&
                    actual[:runtime] == @implementation[:runtime] && actual[:limits] == @implementation[:execution_limits]
            @comparison.reject!(reason: :incomplete_execution_receipt) unless valid
            [observed, actual]
          end

          def terminal_execution?(actual:, **)
            actual[:started] == true && actual[:terminal] == true && actual[:exit_code].is_a?(Integer) && actual[:exit_code].zero? &&
              actual[:signal].nil? && @comparison.identifier?(value: actual[:start_id]) && actual[:pid].is_a?(Integer) && actual[:pid].positive? &&
              actual[:boundary].to_s == 'seatbelt' && @comparison.checksum?(value: actual[:profile_sha256])
          end

          def manifest_source(**)
            source = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: @implementation[:manifest])
            valid = source.valid?(limits: @implementation[:limits], adapter: @implementation.dig(:runtime, :adapter))
            @comparison.reject!(reason: :implementation_binding_mismatch) unless valid
            source
          end

          def validate_invocation!(observed:, actual:, source:, public_input_ref:, **)
            manifest = source.document
            expected = { schema_version: 1, implementation_digest: source.implementation_digest(runtime: @implementation[:runtime]),
                         source_set_digest: source.source_set_digest, entry: manifest[:entry], receiver: manifest[:receiver],
                         method: manifest[:method], calling_convention: manifest[:calling_convention], input_digest: public_input_ref[:digest] }
            valid = expected.all? { |key, value| observed[key] == value } && actual[:invocation] == expected &&
                    @implementation[:source_set_digest] == observed[:source_set_digest]
            @comparison.reject!(reason: :execution_binding_mismatch) unless valid
            digest = Legion::Extensions::Exec::Helpers::SourceManifest.digest(value: observed.except(:observation_digest))
            @comparison.reject!(reason: :observation_digest_mismatch) unless digest == observed[:observation_digest]
          end

          def verify_output!(observed:, execution:, **)
            stdout = Base64.strict_decode64(execution[:stdout_base64].to_s)
            @comparison.reject!(reason: :execution_output_too_large) if stdout.bytesize > execution[:limits][:output_bytes]
            decoder = Legion::Extensions::Exec::Helpers::StrictJson.new(bytes: stdout)
            value = decoder.call
            valid = value.is_a?(Hash) && value.keys.sort == %i[output unchanged] &&
                    @comparison.exact_object?(left: @comparison.json_value(value: value[:output]), right: @comparison.json_value(value: observed[:output])) &&
                    Digest::SHA256.hexdigest(decoder.members.fetch(:output)) == observed[:output_digest]
            @comparison.reject!(reason: :output_digest_mismatch) unless valid
          rescue ArgumentError, Legion::Extensions::Exec::Helpers::StrictJson::Invalid => e
            handle_exception(e, level: :warn, operation: :read_execution_output)
            @comparison.reject!(reason: :invalid_execution_output)
          end

          def prediction(record:, definition:, public_input_ref:, reference:, **)
            receipt = validate_prediction!(record: record, public_input_ref: public_input_ref)
            validate_prediction_output!(record: record, receipt: receipt)
            validate_consumption!(record: record, receipt: receipt)
            { case_id: definition[:case_id], public_input_ref: public_input_ref, observation_ref: reference, output: record[:output] }
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :read_prediction_output)
            @comparison.reject!(reason: :prediction_output_unavailable)
          end

          def validate_prediction!(record:, public_input_ref:, **)
            receipt = record[:value]
            valid = receipt.is_a?(Hash) && receipt[:kind].to_s == 'external_prediction' &&
                    @comparison.identifier?(value: receipt[:source_operation]) && @comparison.checksum?(value: receipt[:implementation_digest]) &&
                    @comparison.checksum?(value: receipt[:output_digest]) && @comparison.identifier?(value: receipt[:observed_at])
            @comparison.reject!(reason: :prediction_binding_mismatch) unless valid
            expected = { source_operation: @implementation[:source_operation], implementation_ref: @implementation_ref,
                         implementation_digest: @implementation[:implementation_digest], input_digest: public_input_ref[:digest] }
            @comparison.reject!(reason: :prediction_binding_mismatch) unless expected.all? { |key, value| receipt[key] == value }
            validate_native_prediction!(record: record, receipt: receipt, public_input_ref: public_input_ref)
            receipt
          end

          def validate_native_prediction!(record:, receipt:, public_input_ref:, **)
            if record.key?(:source_operation) && record[:source_operation] != receipt[:source_operation]
              @comparison.reject!(reason: :prediction_binding_mismatch)
            end
            if record.key?(:function_id) && !record[:operation_id]
              valid = record[:input_ref] == public_input_ref[:reference] && record[:input_digest] == public_input_ref[:digest]
              @comparison.reject!(reason: :prediction_binding_mismatch) unless valid
            end
            return unless receipt.key?(:native_task_ref) && (receipt[:native_task_ref].nil? || receipt[:native_task_ref] != record[:native_task_ref])

            @comparison.reject!(reason: :native_prediction_identity_mismatch)
          end

          def validate_prediction_output!(record:, receipt:, **)
            bytes = record[:output_bytes]
            valid = bytes.is_a?(String) && Digest::SHA256.hexdigest(bytes) == receipt[:output_digest] && record.key?(:output)
            @comparison.reject!(reason: :prediction_output_unavailable) unless valid
            actual = @comparison.json_value(value: json_load(bytes))
            @comparison.reject!(reason: :prediction_output_mismatch) unless @comparison.exact_object?(left:  actual,
                                                                                                      right: @comparison.json_value(value: record[:output]))
          end

          def validate_consumption!(record:, receipt:, **)
            consumption = record[:consumption_record]
            valid = consumption.is_a?(Hash) && consumption[:reference] == receipt[:consumption_ref] && consumption[:digest] == receipt[:consumption_digest]
            @comparison.reject!(reason: :consumption_unavailable) unless valid && consumption[:value].is_a?(Hash)
            bindings = receipt.slice(:source_operation, :implementation_digest, :input_digest, :output_digest)
            @comparison.reject!(reason: :consumption_binding_mismatch) unless bindings.all? { |key, value| consumption[:value][key] == value }
          end
        end
      end
    end
  end
end
