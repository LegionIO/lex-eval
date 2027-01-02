# frozen_string_literal: true

require 'digest/sha2'
require 'legion/json/helper'
require 'legion/logging/helper'
require 'legion/extensions/eval/helpers/comparison_store'
require 'legion/extensions/eval/helpers/behavior_comparison'
require 'legion/extensions/eval/helpers/behavior_observation'

module Legion
  module Extensions
    module Eval
      module Helpers
        # One configured assessment owner. References never select a store.
        class BehaviorContract
          include Legion::JSON::Helper
          include Legion::Logging::Helper

          def initialize(root:, reader:, limits:, operation_id: nil, input_digest: nil, **)
            @codec = Legion::Extensions::Eval::Helpers::ComparisonCodec
            @comparison = Legion::Extensions::Eval::Helpers::BehaviorComparison
            @root = root
            @reader = reader
            @limits = limits
            @operation_id = operation_id
            @input_digest = input_digest
            valid = limits.is_a?(Hash) && %i[max_cases input_bytes record_bytes].all? { |key| limits[key].is_a?(Integer) && limits[key].positive? }
            @codec.reject!(reason: :invalid_behavior_limits) unless valid
            @codec.reject!(reason: :material_reader_required) unless reader.respond_to?(:call)
          end

          def freeze_checks(definition:, verifier:, **)
            log.debug 'operation=freeze_behavior status=received'
            identity = @codec.digest(value: { definition: definition, verifier: verifier })
            store.synchronize do
              original = store.read(name: 'behavior-definition.json')
              if original
                @codec.reject!(reason: :immutable_record_conflict) unless original[:payload][:input_digest] == identity
                return sealed(record: original)
              end
            end
            payload = prepare(definition: definition, verifier: verifier).merge(input_digest: identity)
            record = store.synchronize { store.write(name: 'behavior-definition.json', payload: payload) }
            sealed(record: record)
          rescue Legion::Extensions::Eval::Helpers::CheckComparisonError => e
            handle_exception(e, level: :warn, operation: :freeze_behavior)
            unassessed(reason: storage_reason(reason: e.reason))
          rescue SystemCallError, IOError => e
            handle_exception(e, level: :warn, operation: :freeze_behavior)
            unassessed(reason: :evaluator_unavailable)
          end

          def read(reference:, **)
            original(reference: reference)
          rescue Legion::Extensions::Eval::Helpers::CheckComparisonError => e
            handle_exception(e, level: :warn, operation: :read_behavior)
            unassessed(reason: storage_reason(reason: e.reason))
          rescue SystemCallError, IOError => e
            handle_exception(e, level: :warn, operation: :read_behavior)
            unassessed(reason: :evaluator_unavailable)
          end

          def prepare(definition:, verifier:, **)
            validate_contract!(definition: definition)
            provenance = verifier_provenance(definition: definition, verifier: verifier)
            controls = provenance[:cases]
            validate_controls!(controls: controls, cases: definition[:cases])
            prepared = definition[:cases].map do |row|
              control = controls.find { |item| item[:case_id] == row[:case_id] }
              prepare_case(definition: definition, row: row, control: control, source: provenance[:origins])
            end
            baseline_checks = prepared.flat_map { |row| row[:baseline_checks] }
            @codec.reject!(reason: :unreproduced_parent_failure) if definition[:parent_ref] && baseline_checks.none? { |check| check[:status] == 'failed' }
            kinds = prepared.map { |row| row[:evidence_kind] }.uniq
            @codec.reject!(reason: :mixed_observation_kinds) unless kinds.size == 1
            { schema_version: 2, definition: definition, verifier: verifier,
              baseline_checks: baseline_checks, evidence_kind: kinds.first }
          end

          def validate_contract!(definition:, **)
            @comparison.validate_definition!(definition: definition)
            required = %i[schema_version scope_ref behavior_ref parent_ref obligations cases protected_check_ids policy_ref policy_digest limits verifier_ref]
            @codec.reject!(reason: :invalid_behavior_definition) unless (required - definition.keys).empty?
            @codec.reject!(reason: :invalid_behavior_scope) unless @comparison.identifier?(value: definition[:scope_ref])
            @codec.reject!(reason: :behavior_definition_too_large) if @codec.encode(value: definition).bytesize > @limits[:input_bytes]
            @codec.reject!(reason: :too_many_cases) if definition[:cases].size > @limits[:max_cases]
            valid_limits = definition[:limits].is_a?(Hash) && @limits.all? do |key, ceiling|
              limit = definition[:limits][key]
              limit.is_a?(Integer) && limit.positive? && limit <= ceiling
            end
            @codec.reject!(reason: :invalid_behavior_limits) unless valid_limits
            validate_reference!(reference: definition[:policy_ref])
            @codec.reject!(reason: :policy_binding_mismatch) unless definition[:policy_ref][:digest] == definition[:policy_digest]
          end

          def verifier_provenance(definition:, verifier:, **)
            @codec.reject!(reason: :verifier_binding_mismatch) unless verifier == definition[:verifier_ref]
            verifier_record = material(reference: verifier)
            provenance = verifier_record[:value]
            source = validate_provenance!(provenance: provenance)
            independent_material(reference: verifier, source: source)
            material(reference: definition[:behavior_ref], decode: false)
            independent_material(reference: definition[:policy_ref], source: source, decode: false)
            provenance.merge(origins: source)
          end

          def validate_controls!(controls:, cases:, **)
            valid = controls.is_a?(Array) && controls.all?(Hash) && controls.all? { |row| @comparison.identifier?(value: row[:case_id]) } &&
                    controls.map { |row| row[:case_id] }.sort == cases.map { |row| row[:case_id] }.sort
            @codec.reject!(reason: :invalid_control_definition) unless valid
          end

          def grade(evaluator_ref:, implementation_ref:, observation_refs:, **)
            log.debug 'operation=grade_behavior status=received'
            valid = @comparison.identifier?(value: @operation_id) && @codec.checksum?(value: @input_digest)
            @codec.reject!(reason: :operation_identity_required) unless valid
            frozen = original(reference: evaluator_ref)
            payload = frozen[:payload]
            @codec.reject!(reason: :unsupported_evaluator) unless payload.is_a?(Hash) && payload[:schema_version] == 2
            definition = payload[:definition]
            @comparison.validate_definition!(definition: definition)
            validate_reference!(reference: implementation_ref)
            unless observation_refs.is_a?(Array) && observation_refs.any? && observation_refs.uniq == observation_refs
              @codec.reject!(reason: :invalid_observation_references)
            end
            observation_refs.each { |reference| validate_reference!(reference: reference) }
            identity = { evaluator_ref: evaluator_ref, implementation_ref: implementation_ref, observation_refs: observation_refs,
                         scope_ref: definition[:scope_ref], operation_id: @operation_id, input_digest: @input_digest }
            key = @codec.digest(value: identity.slice(:scope_ref, :operation_id))
            digest = @codec.digest(value: identity)
            previous = store.synchronize do
              attempt = store.read(name: "behavior-attempt-#{key}.json")
              if attempt
                @codec.reject!(reason: :first_attempt_conflict) unless attempt[:payload][:input_digest] == digest
                record = store.read(name: "behavior-grade-#{key}.json")
                next(record ? graded(record: record) : unassessed(reason: :assessment_incomplete))
              end
              store.write(name: "behavior-attempt-#{key}.json", payload: { input_digest: digest, identity: identity })
              nil
            end
            return previous if previous

            result = assess_recorded(frozen: payload, implementation_ref: implementation_ref, observation_refs: observation_refs)
            result = result.merge(schema_version: 2, evaluator_ref: evaluator_ref, evaluator_digest: frozen[:digest],
                                  scope_ref: definition[:scope_ref], operation_id: @operation_id, input_digest: @input_digest,
                                  implementation_ref: implementation_ref, parent_ref: definition[:parent_ref], observation_refs: observation_refs)
            record = store.synchronize { store.write(name: "behavior-grade-#{key}.json", payload: result) }
            graded(record: record)
          rescue Legion::Extensions::Eval::Helpers::CheckComparisonError => e
            handle_exception(e, level: :warn, operation: :grade_behavior)
            unassessed(reason: storage_reason(reason: e.reason))
          rescue SystemCallError, IOError => e
            handle_exception(e, level: :warn, operation: :grade_behavior)
            unassessed(reason: :evaluator_unavailable)
          end

          def validate_provenance!(provenance:, **)
            @codec.reject!(reason: :independent_provenance_unavailable) unless provenance.is_a?(Hash)
            evaluator = provenance[:evaluator_ref]
            proposer = provenance[:proposer_ref]
            validate_reference!(reference: evaluator)
            validate_reference!(reference: proposer)
            @codec.reject!(reason: :independent_provenance_unavailable) if evaluator == proposer || evaluator[:digest] == proposer[:digest]
            records = { evaluator: material(reference: evaluator, decode: false), proposer: material(reference: proposer, decode: false) }
            origin = producer_origin(record: records[:evaluator])
            @codec.reject!(reason: :independent_provenance_unavailable) if origin && origin == producer_origin(record: records[:proposer])
            records
          end

          def assess(frozen:, implementation_ref:, observation_refs:, **)
            definition = frozen[:definition]
            implementation = material(reference: implementation_ref)[:value]
            valid = implementation.is_a?(Hash) && implementation[:scope_ref] == definition[:scope_ref] && implementation[:parent_ref] == definition[:parent_ref]
            @codec.reject!(reason: :implementation_binding_mismatch) unless valid
            provenance = material(reference: frozen[:verifier])[:value]
            sources = validate_provenance!(provenance: provenance)
            expected = definition[:cases].to_h do |row|
              [row[:case_id], independent_material(reference: row[:expected_ref], source: sources)[:value]]
            end
            observations = read_observations(definition: definition, implementation: implementation,
                                             implementation_ref: implementation_ref, references: observation_refs,
                                             evidence_kind: frozen[:evidence_kind])
            @comparison.evaluate(definition: definition, observations: observations, expected: expected).merge(
              evidence_kind: frozen[:evidence_kind], source_set_digest: implementation[:source_set_digest]
            )
          end

          def assess_recorded(frozen:, implementation_ref:, observation_refs:, **)
            assess(frozen: frozen, implementation_ref: implementation_ref, observation_refs: observation_refs)
          rescue Legion::Extensions::Eval::Helpers::CheckComparisonError => e
            handle_exception(e, level: :warn, operation: :assess_behavior)
            checks = frozen[:definition][:obligations].map { |row| { id: row[:id], status: 'unknown' } }
            @comparison.unassessed(reason: e.reason).merge(checks: checks, unknown: checks.map { |row| row[:id] },
                                                           evidence_kind: frozen[:evidence_kind], source_set_digest: nil)
          end

          def prepare_case(definition:, row:, control:, source:, **)
            @codec.reject!(reason: :behavior_binding_mismatch) unless row[:behavior_ref] == definition[:behavior_ref]
            @codec.reject!(reason: :invalid_reset_commitment) unless @codec.checksum?(value: row[:reset_sha256])
            row[:public_input_refs].each { |reference| material(reference: reference) }
            expected = independent_material(reference: row[:expected_ref], source: source)[:value]
            @codec.reject!(reason: :invalid_control_definition) unless row[:control_ref] == control[:competent_ref]
            current = control_definition(definition: definition, row: row)
            good = verify_controls(definition: current, control: control, expected: expected, source: source)
            checks = parent_baseline(definition: current, row: row, control: control, expected: expected, source: source)
            { baseline_checks: checks, evidence_kind: good[:execution_refs].empty? ? 'external_prediction' : 'exec' }
          end

          def control_definition(definition:, row:, **)
            current = definition.merge(cases: [row], obligations: definition[:obligations].select { |item| item[:case_id] == row[:case_id] })
            current.merge(protected_check_ids: definition[:protected_check_ids] & current[:obligations].map { |item| item[:id] })
          end

          def verify_controls(definition:, control:, expected:, source:, **)
            good = control_result(definition: definition, reference: control[:competent_ref], expected: expected, source: source)
            wrong = control_result(definition: definition, reference: control[:wrong_ref], expected: expected, source: source)
            valid = good[:assessment_status] == 'assessed' && good[:verdict] == 'pass' &&
                    wrong[:assessment_status] == 'assessed' && wrong[:verdict] == 'fail'
            @codec.reject!(reason: :invalid_control) unless valid
            @codec.reject!(reason: :mixed_control_kinds) unless good[:execution_refs].empty? == wrong[:execution_refs].empty?
            @codec.reject!(reason: :repeated_control_observation) if good[:control_observation_refs].intersect?(wrong[:control_observation_refs])
            good
          end

          def parent_baseline(definition:, row:, control:, expected:, source:, **)
            parent = definition[:parent_ref]
            return absence_baseline(definition: definition, row: row, control: control, source: source) unless parent

            valid = row[:shared_parent] == parent && control[:parent_ref] == parent && !row.key?(:absence_ref)
            @codec.reject!(reason: :parent_binding_mismatch) unless valid
            baseline = control_result(definition: definition, reference: parent, expected: expected, source: source)
            @codec.reject!(reason: :unassessed_parent_evidence) unless baseline[:assessment_status] == 'assessed'
            passed = baseline[:checks].select { |item| item[:status] == 'passed' }.map { |item| item[:id] }
            @codec.reject!(reason: :prior_positive_mismatch) unless passed.sort == row[:prior_positive_check_ids].sort
            baseline[:checks]
          end

          def absence_baseline(definition:, row:, control:, source:, **)
            @codec.reject!(reason: :absence_binding_mismatch) unless row[:absence_ref] == control[:absence_ref] && !row.key?(:shared_parent)
            @codec.reject!(reason: :invalid_absence_prior_checks) unless row[:prior_positive_check_ids].empty?
            evidence = independent_material(reference: row[:absence_ref], source: source)[:value]
            valid = evidence.is_a?(Hash) && evidence[:scope_ref] == definition[:scope_ref] && evidence[:behavior_ref] == definition[:behavior_ref] &&
                    evidence[:matches].is_a?(Array) && evidence[:matches].empty? && evidence[:searched_refs].is_a?(Array) && evidence[:searched_refs].any? &&
                    evidence[:limit].is_a?(Integer) && evidence[:limit].positive? && evidence[:searched_refs].size <= evidence[:limit]
            @codec.reject!(reason: :absence_evidence_unavailable) unless valid
            evidence[:searched_refs].each { |reference| material(reference: reference, decode: false) }
            []
          end

          def independent_material(reference:, source:, decode: true, **)
            record = material(reference: reference, decode: decode)
            @codec.reject!(reason: :independent_provenance_unavailable) if record[:digest] == source[:proposer][:digest]
            origin = producer_origin(record: record)
            if origin
              evaluator = producer_origin(record: source[:evaluator])
              proposer = producer_origin(record: source[:proposer])
              @codec.reject!(reason: :independent_provenance_unavailable) unless origin == evaluator && origin != proposer
            end
            record
          end

          def producer_origin(record:, **)
            unless record[:operation_id]
              return unless record.key?(:native_task_ref) || record.key?(:function_id)

              @codec.reject!(reason: :independent_provenance_unavailable) unless native_origin?(record: record)
              return [record[:scope_ref], record[:native_task_ref], record[:function_id]]
            end

            valid = @comparison.identifier?(value: record[:operation_id]) && @comparison.identifier?(value: record[:scope_ref]) &&
                    @codec.checksum?(value: record[:input_digest])
            @codec.reject!(reason: :independent_provenance_unavailable) unless valid
            [record[:scope_ref], record[:operation_id], record[:input_digest]]
          end

          def native_origin?(record:, **)
            %i[native_task_ref function_id].all? { |key| record[key].is_a?(Integer) && record[key].positive? } &&
              %i[scope_ref input_ref source_operation].all? { |key| @comparison.identifier?(value: record[key]) } &&
              @codec.checksum?(value: record[:input_digest])
          end

          def control_result(definition:, reference:, expected:, source:, **)
            document = independent_material(reference: reference, source: source)[:value]
            valid = document.is_a?(Hash) && document[:observations].is_a?(Array) && document[:observations].all?(Hash)
            @codec.reject!(reason: :invalid_control_evidence) unless valid
            case_id = definition[:cases].first[:case_id]
            observations = document[:observations].select { |row| row[:case_id] == case_id }
            result = @comparison.evaluate(definition: definition, observations: observations,
                                          expected: { definition[:cases].first[:case_id] => expected })
            result.merge(control_observation_refs: observations.map { |row| @comparison.observation_identity(row: row) })
          end

          def read_observations(definition:, implementation:, implementation_ref:, references:, evidence_kind:, **)
            slots = definition[:cases].flat_map { |row| row[:public_input_refs].map { |input| [row, input] } }
            @codec.reject!(reason: :incomplete_observations) unless references.size == slots.size
            projector = Legion::Extensions::Eval::Helpers::BehaviorObservation.new(
              implementation: implementation, implementation_ref: implementation_ref, kind: evidence_kind
            )
            references.zip(slots).map do |reference, (row, input)|
              record = material(reference: reference, expectation: { scope_ref: definition[:scope_ref] })
              valid = if record[:operation_id]
                        @comparison.identifier?(value: record[:operation_id]) && @codec.checksum?(value: record[:input_digest])
                      else
                        native_origin?(record: record)
                      end
              @codec.reject!(reason: :observation_operation_unavailable) unless valid
              if evidence_kind == 'external_prediction'
                receipt = record[:value]
                @codec.reject!(reason: :invalid_prediction_receipt) unless receipt.is_a?(Hash)
                consumption = { reference: receipt[:consumption_ref], digest: receipt[:consumption_digest] }
                record = record.merge(consumption_record: material(reference: consumption, expectation: { scope_ref: definition[:scope_ref] }))
                if receipt.key?(:output_ref)
                  output = material(reference:   { reference: receipt[:output_ref], digest: receipt[:output_digest] },
                                    expectation: { scope_ref: definition[:scope_ref] })
                  record = record.merge(output_bytes: output[:material], output: output[:value])
                end
              end
              projector.project(record: record, definition: row, public_input_ref: input, reference: reference)
            end
          end

          def material(reference:, expectation: {}, decode: true, **)
            validate_reference!(reference: reference)
            row = @reader.call(reference: reference, expectation: expectation)
            valid = row.is_a?(Hash) && row[:success] == true && row[:reference] == reference[:reference] &&
                    row[:digest] == reference[:digest] && row[:material].is_a?(String)
            @codec.reject!(reason: :unavailable_evidence) unless valid && expectation.all? { |key, value| row[key] == value }
            bytes = row[:material]
            valid = bytes.bytesize <= @limits[:input_bytes] && Digest::SHA256.hexdigest(bytes) == reference[:digest] &&
                    bytes.dup.force_encoding(Encoding::UTF_8).valid_encoding?
            @codec.reject!(reason: :evidence_digest_mismatch) unless valid
            row.merge(value: decode ? json_load(bytes) : nil)
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :read_behavior_material)
            @codec.reject!(reason: :invalid_evidence)
          end

          def validate_reference!(reference:, **)
            valid = reference.is_a?(Hash) && @comparison.identifier?(value: reference[:reference]) && @codec.checksum?(value: reference[:digest])
            @codec.reject!(reason: :invalid_evidence_reference) unless valid
          end

          def original(reference:, **)
            validate_reference!(reference: reference)
            if reference[:reference] == 'behavior-definition.json'
              record = store.read(name: reference[:reference])
              @codec.reject!(reason: :unknown_evaluator) unless record && record[:id] == reference[:digest]
              { reference: record[:artifact], digest: record[:id], payload: record[:payload] }
            else
              resolved = material(reference: reference, expectation: { record_kind: 'behavior_definition' })
              value = resolved[:value]
              @codec.reject!(reason: :unsupported_evaluator) unless value.is_a?(Hash) && value[:schema_version] == 2 && value[:definition].is_a?(Hash)
              digest = @codec.digest(value: { definition: value[:definition], verifier: value[:verifier] })
              @codec.reject!(reason: :evaluator_binding_mismatch) unless digest == value[:input_digest]
              if value[:native_record_digest]
                original_digest = @codec.digest(value: value.except(:status, :native_record_digest))
                @codec.reject!(reason: :evaluator_binding_mismatch) unless original_digest == value[:native_record_digest]
              end
              { reference: resolved[:reference], digest: resolved[:digest], payload: resolved[:value] }
            end
          end

          def store(**)
            @store ||= Legion::Extensions::Eval::Helpers::ComparisonStore.new(root: @root, bytes: @limits[:record_bytes])
          end

          def sealed(record:, **)
            { status: 'sealed', evaluator_ref: { reference: record[:artifact], digest: record[:id] }, evaluator_digest: record[:id] }
          end

          def graded(record:, **)
            record[:payload].merge(status: record[:payload][:verdict], assessment_ref: { reference: record[:artifact], digest: record[:id] },
                                   assessment_digest: record[:id])
          end

          def storage_reason(reason:, **)
            return 'evaluator_unavailable' if %w[comparison_root_required comparison_root_missing private_comparison_root_required
                                                 comparison_key_missing].include?(reason.to_s)

            reason.to_s
          end

          def unassessed(reason:, **)
            { status: 'unassessed', assessment_status: 'unassessed', verdict: 'unassessed', reason: reason.to_s }
          end
        end
      end
    end
  end
end
