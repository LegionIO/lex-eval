# frozen_string_literal: true

require 'legion/logging'
require 'legion/json/helper'
require 'legion/settings/helper'
require 'legion/extensions/eval/helpers/comparison_store'
require 'legion/extensions/eval/helpers/check_comparison_plan'
require 'legion/extensions/eval/helpers/check_vector_evaluation'
require 'legion/extensions/eval/helpers/behavior_contract'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Scores authenticated observations; never issues execution approval.
        class CheckComparison
          include Legion::Logging::Helper
          include Legion::JSON::Helper
          include Legion::Settings::Helper

          def initialize(root:, reader:, evaluator:, **)
            @codec = Legion::Extensions::Eval::Helpers::ComparisonCodec
            @codec.reject!(reason: :execution_reader_required) unless reader.respond_to?(:call)
            @limits = settings[:comparison]
            @store = Legion::Extensions::Eval::Helpers::ComparisonStore.new(root: root, bytes: @limits[:record_bytes])
            @evidence = Legion::Extensions::Eval::Helpers::CheckVectorEvaluation.new(evaluator: evaluator)
            @behavior = Legion::Extensions::Eval::Helpers::BehaviorContract.new(root: root, reader: reader, limits: settings[:behavior])
            @plan_helper = Legion::Extensions::Eval::Helpers::CheckComparisonPlan.new(reader: reader, evidence: @evidence,
                                                                                      limits: @limits, behavior: @behavior)
          end

          def freeze_plan(plan:, **)
            log.debug 'operation=freeze_comparison status=received'
            return freeze_panel(plan: plan) if plan.is_a?(Hash) && plan[:schema_version] == 2

            @store.synchronize do
              previous = @store.read(name: 'plan.json')
              if previous
                @codec.reject!(reason: :immutable_plan_conflict) unless previous[:payload][:input_digest] == @codec.digest(value: plan)
                return plan_result(record: previous)
              end
              plan_result(record: @store.write(name: 'plan.json', payload: @plan_helper.prepare(plan: plan)))
            end
          end

          def freeze_panel(plan:, **)
            previous = @store.synchronize { @store.read(name: 'plan.json') }
            return frozen_panel_result(record: previous, plan: plan) if previous

            prepared = @plan_helper.prepare(plan: plan)
            @store.synchronize do
              previous = @store.read(name: 'plan.json')
              return frozen_panel_result(record: previous, plan: plan) if previous

              plan_result(record: @store.write(name: 'plan.json', payload: prepared))
            end
          end

          def frozen_panel_result(record:, plan:, **)
            @codec.reject!(reason: :immutable_plan_conflict) unless record[:payload][:input_digest] == @codec.digest(value: plan)
            plan_result(record: record)
          end

          def evaluate(plan_id:, arm_id:, case_id:, source:, execution_binding:, **)
            log.debug 'operation=evaluate_comparison status=received'
            source = source.dup.freeze if source.is_a?(String)
            slot = { arm_id: arm_id, case_id: case_id }
            key = slot_key(slot: slot)
            input_digest = @codec.digest(value: { source: source, reference: execution_binding })
            @store.synchronize do
              load_plan!(plan_id: plan_id)
              @codec.reject!(reason: :unsupported_schema) unless @definition[:schema_version] == 1
              index = @definition[:order].index(slot)
              @codec.reject!(reason: :unknown_attempt) unless index
              return replay(key: key, input_digest: input_digest) if @store.exists?(name: "attempt-#{key}.json")

              predecessors = @definition[:order].first(index)
              @codec.reject!(reason: :attempt_order_violation) unless predecessors.all? { |item| @store.exists?(name: "vector-#{slot_key(slot: item)}.json") }
              @store.write(name: "attempt-#{key}.json", payload: slot.merge(plan_id: plan_id, input_digest: input_digest))
            end
            evaluate_first(slot: slot, key: key, source: source, reference: execution_binding, input_digest: input_digest)
          end

          def evaluate_observations(plan_id:, arm_id:, case_id:, observation_refs:, **)
            log.debug 'operation=evaluate_panel_observations status=received'
            slot = { arm_id: arm_id, case_id: case_id }
            key = slot_key(slot: slot)
            input_digest = @codec.digest(value: observation_refs)
            @store.synchronize do
              load_plan!(plan_id: plan_id)
              @codec.reject!(reason: :unsupported_schema) unless @definition[:schema_version] == 2
              index = @definition[:order].index(slot)
              @codec.reject!(reason: :unknown_attempt) unless index
              return replay(key: key, input_digest: input_digest) if @store.exists?(name: "attempt-#{key}.json")

              predecessors = @definition[:order].first(index)
              @codec.reject!(reason: :attempt_order_violation) unless predecessors.all? { |item| @store.exists?(name: "vector-#{slot_key(slot: item)}.json") }
              @store.write(name: "attempt-#{key}.json", payload: slot.merge(plan_id: plan_id, input_digest: input_digest))
            end
            evaluate_panel_first(slot: slot, key: key, observation_refs: observation_refs)
          end

          def evaluate_panel_first(slot:, key:, observation_refs:, **)
            result = begin
              frozen = @behavior.read(reference: @definition[:common_pins][:evaluator_ref])
              @codec.reject!(reason: :evaluator_unavailable) unless frozen[:payload]
              full = frozen[:payload][:definition]
              row = full[:cases].find { |item| item[:case_id] == slot[:case_id] }
              @codec.reject!(reason: :panel_definition_changed) unless row && @codec.encode(value: row) ==
                                                                              @codec.encode(value: case_definition(case_id: slot[:case_id]))
              commitment = @definition[:common_pins][:arm_commitments].fetch(slot[:arm_id].to_sym)
              implementation = @behavior.material(reference: commitment[:implementation_ref])[:value]
              @codec.reject!(reason: :implementation_binding_mismatch) unless implementation.is_a?(Hash) &&
                                                                              implementation[:source_set_digest] == commitment[:source_set_digest]
              one = full.merge(cases: [row], obligations: full[:obligations].select { |item| item[:case_id] == slot[:case_id] })
              one[:protected_check_ids] = full[:protected_check_ids] & one[:obligations].map { |item| item[:id] }
              @behavior.assess(frozen: frozen[:payload].merge(definition: one), implementation_ref: commitment[:implementation_ref],
                               observation_refs: observation_refs)
            rescue Legion::Extensions::Eval::Helpers::CheckComparisonError => e
              handle_exception(e, level: :warn, operation: :evaluate_panel_observations)
              { assessment_status: 'unassessed', checks: [], execution_refs: [], reason: e.reason }
            rescue SystemCallError, IOError => e
              handle_exception(e, level: :warn, operation: :evaluate_panel_observations)
              { assessment_status: 'unassessed', checks: [], execution_refs: [], reason: 'evaluator_unavailable' }
            end
            @store.synchronize do
              result = verify_panel_start_uniqueness(result: result, observation_refs: observation_refs)
              seal_vector(slot: slot, key: key, result: result, observation_refs: observation_refs, execution_refs: result[:execution_refs],
                          source_set_digest: result[:source_set_digest])
            end
          end

          def verify_panel_start_uniqueness(result:, observation_refs:, **)
            return result unless result[:assessment_status] == 'assessed'

            previous = @definition[:order].filter_map { |slot| @store.read(name: "vector-#{slot_key(slot: slot)}.json") }
            reused = previous.any? do |record|
              payload = record[:payload]
              (payload[:execution_refs] || []).intersect?(result[:execution_refs]) ||
                (payload[:observation_refs] || []).intersect?(observation_refs)
            end
            reused ? result.merge(assessment_status: 'unassessed', checks: [], reason: 'reused_execution_reference') : result
          end

          def score(plan_id:, **)
            log.debug 'operation=score_comparison status=received'
            @store.synchronize do
              load_plan!(plan_id: plan_id)
              return unassessed(reason: :blinding_violation) if @store.exists?(name: 'early-origin.json')

              previous = @store.read(name: 'scorecard.json')
              return score_result(record: previous, terminal: true) if previous

              vectors = @definition[:order].map { |slot| @store.read(name: "vector-#{slot_key(slot: slot)}.json") }
              return unassessed(reason: :missing_vectors) if vectors.any?(&:nil?)

              payload = score_payload(plan_id: plan_id, vectors: vectors)
              score_result(record: @store.write(name: 'scorecard.json', payload: payload), terminal: false)
            end
          end

          def decide(plan_id:, reveal:, **)
            log.debug 'operation=decide_comparison status=received'
            @store.synchronize do
              load_plan!(plan_id: plan_id)
              recorded = @store.read(name: 'decision.json')
              return decision_result(record: recorded, terminal: true) if recorded

              scorecard = @store.read(name: 'scorecard.json')
              unless scorecard
                @store.write(name: 'early-origin.json', payload: { plan_id: plan_id, event: 'early_origin_disclosure' })
                return unassessed(reason: :early_origin_disclosure)
              end
              return unassessed(reason: :blinding_violation) if @store.exists?(name: 'early-origin.json')
              return unassessed(reason: :unassessed_vectors) unless scorecard[:payload][:status] == 'scored'

              validate_reveal!(reveal: reveal)
              validate_implementations!(reveal: reveal)
              scores = scorecard[:payload][:scores].transform_keys(&:to_s)
              subject = reveal[:subject_arm_id]
              prior_losses = scorecard[:payload][:lost_prior_positives][subject.to_sym]
              status, reason = decision_status(reveal: reveal, scores: scores, prior_losses: prior_losses)
              record = @store.write(name: 'decision.json', payload: { plan_id: plan_id, scorecard_id: scorecard[:id],
                                                                      status: status, reason: reason, subject_arm_id: subject })
              decision_result(record: record, terminal: false)
            end
          end

          def score_payload(plan_id:, vectors:, **)
            scores = @definition[:arms].to_h { |arm| [arm, 0] }
            losses = @definition[:arms].to_h { |arm| [arm, []] }
            vectors.each do |record|
              vector = record[:payload]
              next unless vector[:assessment_status] == 'assessed'

              scores[vector[:arm_id]] += 1 if vector[:checks].any? && vector[:checks].all? { |check| check[:status] == 'passed' }
              losses[vector[:arm_id]].concat(prior_losses(vector: vector))
            end
            assessed = vectors.all? { |record| record[:payload][:assessment_status] == 'assessed' && record[:payload][:checks].any? }
            payload = { plan_id: plan_id, status: assessed ? 'scored' : 'unassessed', scores: scores,
                        lost_prior_positives: losses, vector_ids: vectors.map { |record| record[:id] } }
            @definition[:schema_version] == 2 ? payload.merge(schema_version: 2) : payload
          end

          def prior_losses(vector:, **)
            before = case_definition(case_id: vector[:case_id])[:prior_positive_check_ids]
            vector[:checks].filter_map do |check|
              { case_id: vector[:case_id], check_id: check[:id] } if before.include?(check[:id]) && check[:status] != 'passed'
            end
          end

          def load_plan!(plan_id:, **)
            @plan = @store.read(name: 'plan.json')
            @codec.reject!(reason: :unknown_plan) unless @plan && @plan[:id] == plan_id
            @definition = @plan[:payload][:definition]
            @codec.reject!(reason: :execution_reader_changed) unless @plan[:payload][:reader_identity] == @plan_helper.reader_identity
          end

          def slot_key(slot:, **)
            @codec.digest(value: slot)
          end

          def case_definition(case_id:, **)
            @definition[:cases].find { |item| item[:case_id] == case_id }
          end

          def replay(key:, input_digest:, **)
            attempt = @store.read(name: "attempt-#{key}.json")
            @codec.reject!(reason: :first_attempt_conflict) unless attempt[:payload][:input_digest] == input_digest
            vector = @store.read(name: "vector-#{key}.json")
            vector ? vector_result(record: vector) : unassessed(reason: :attempt_incomplete)
          end

          def evaluate_first(slot:, key:, source:, reference:, input_digest:, **)
            execution_payload = nil
            result = begin
              row = case_definition(case_id: slot[:case_id])
              controls = %i[spec_file prelude_file mapping_file control_file].to_h do |name|
                [name, @plan_helper.file_bytes(reference: row[name])]
              end
              @codec.reject!(reason: :invalid_source) unless source.is_a?(String)
              expectation = slot.merge(raw_source_sha256: Digest::SHA256.hexdigest(source), parent: row[:shared_parent],
                                       reset_sha256: row[:reset_sha256], common_pins: @definition[:common_pins])
              proof = @plan_helper.authenticate(reference: reference, expectation: expectation)
              validate_observation!(proof: proof)
              proof = @codec.canonical(value: proof).then { |value| json_load(json_dump(value)) }
              prepared = @plan[:payload][:prepared_cases].find { |item| item[:case_id] == slot[:case_id] }
              result = @evidence.evaluate(source: source, prelude: controls[:prelude_file], spec_code: controls[:spec_file],
                                          mapping: prepared[:mapping], spec_sha256: row[:spec_file][:sha256], input_bytes: @limits[:input_bytes])
              execution_payload = slot.merge(plan_id: @plan[:id], input_digest: input_digest, proof: proof, result: result)
              result
            rescue Legion::Extensions::Eval::Helpers::CheckComparisonError => e
              handle_exception(e, level: :warn, operation: :evaluate_check_vector)
              { assessment_status: 'unassessed', checks: [], reason: e.reason }
            rescue SystemCallError, IOError => e
              handle_exception(e, level: :warn, operation: :evaluate_check_vector)
              { assessment_status: 'unassessed', checks: [], reason: 'execution_unavailable' }
            end

            @store.synchronize do
              execution = @store.write(name: "execution-#{key}.json", payload: execution_payload) if execution_payload
              seal_vector(slot: slot, key: key, result: result, execution_id: execution && execution[:id])
            end
          end

          def validate_observation!(proof:, **)
            observed = Time.iso8601(proof[:observed_at].to_s)
            frozen = Time.iso8601(@plan[:payload][:frozen_at])
            job = proof[:job_ref]
            valid = observed >= frozen && job.is_a?(Hash) && job[:pid].is_a?(Integer) && job[:pid].positive? &&
                    job[:id].is_a?(String) && !job[:id].empty? && proof[:request_id].is_a?(String) && !proof[:request_id].empty? &&
                    @codec.checksum?(value: proof[:implementation_sha256])
            @codec.reject!(reason: :invalid_native_observation) unless valid
          rescue ArgumentError => e
            handle_exception(e, level: :warn, operation: :validate_observation)
            @codec.reject!(reason: :invalid_native_observation)
          end

          def seal_vector(slot:, key:, result:, execution_id: nil, observation_refs: nil, execution_refs: nil, source_set_digest: nil, **)
            payload = slot.merge(plan_id: @plan[:id], assessment_status: result[:assessment_status], checks: result[:checks],
                                 reason: result[:reason], execution_id: execution_id)
            if @definition[:schema_version] == 2
              payload = payload.merge(observation_refs: observation_refs, execution_refs: execution_refs, source_set_digest: source_set_digest)
            end
            vector_result(record: @store.write(name: "vector-#{key}.json", payload: payload))
          end

          def vector_result(record:, **)
            payload = record[:payload]
            result = { status: payload[:assessment_status], reason: payload[:reason], vector_id: record[:id],
                       plan_id: payload[:plan_id], arm_id: payload[:arm_id], case_id: payload[:case_id], checks: payload[:checks] }
            payload.key?(:execution_refs) ? result.merge(observation_refs: payload[:observation_refs], execution_refs: payload[:execution_refs]) : result
          end

          def plan_result(record:, **)
            { status: 'sealed', plan_id: record[:id], record_sha256: record[:record_sha256],
              frozen_at: record[:payload][:frozen_at] }
          end

          def score_result(record:, terminal:, **)
            payload = record[:payload]
            { status: payload[:status], plan_id: payload[:plan_id], scores: payload[:scores].transform_keys(&:to_s),
              scorecard_id: record[:id], record_sha256: record[:record_sha256], terminal: terminal }
          end

          def decision_result(record:, terminal:, **)
            record[:payload].merge(decision_id: record[:id], record_sha256: record[:record_sha256], terminal: terminal)
          end

          def validate_reveal!(reveal:, **)
            @codec.reject!(reason: :origin_commitment_mismatch) unless @codec.digest(value: reveal) == @definition[:origin_commitment_sha256]
            subject = reveal[:subject_arm_id]
            others = reveal[:comparator_arm_ids]
            digests = reveal[:implementation_digests]
            valid = reveal[:comparison_id] == @definition[:comparison_id] && @definition[:arms].include?(subject) &&
                    others.is_a?(Array) && others.sort == (@definition[:arms] - [subject]).sort &&
                    digests.is_a?(Hash) && digests.keys.map(&:to_s).sort == @definition[:arms].sort &&
                    digests.values.all? { |value| @codec.checksum?(value: value) } && @codec.checksum?(value: reveal[:nonce])
            valid &&= valid_panel_reveal?(reveal: reveal) if @definition[:schema_version] == 2
            @codec.reject!(reason: :invalid_origin_reveal) unless valid
          end

          def valid_panel_reveal?(reveal:, **)
            sources = reveal[:source_set_digests]
            sources.is_a?(Hash) && sources.keys.map(&:to_s).sort == @definition[:arms].sort &&
              sources.values.all? { |value| @codec.checksum?(value: value) }
          end

          def validate_implementations!(reveal:, **)
            digests = reveal[:implementation_digests].transform_keys(&:to_s)
            if @definition[:schema_version] == 2
              commitments = @definition[:common_pins][:arm_commitments]
              sources = reveal[:source_set_digests].transform_keys(&:to_s)
              @definition[:arms].each do |arm|
                item = commitments.fetch(arm.to_sym)
                @codec.reject!(reason: :implementation_binding_mismatch) unless item[:implementation_ref][:digest] == digests[arm] &&
                                                                                item[:source_set_digest] == sources[arm]
              end
              return
            end
            @definition[:order].each do |slot|
              execution = @store.read(name: "execution-#{slot_key(slot: slot)}.json")
              actual = execution && execution[:payload][:proof][:implementation_sha256]
              @codec.reject!(reason: :implementation_binding_mismatch) unless actual == digests[slot[:arm_id]]
            end
          end

          def decision_status(reveal:, scores:, prior_losses:, **)
            digests = reveal[:implementation_digests].transform_keys(&:to_s)
            subject = reveal[:subject_arm_id]
            others = reveal[:comparator_arm_ids]
            return %w[tie equivalent_implementation] if others.any? { |arm| digests[arm] == digests[subject] }
            return %w[loss prior_positive_regression] unless prior_losses.empty?

            comparison = scores[subject] <=> others.map { |arm| scores[arm] }.max
            if @definition[:schema_version] == 2 && comparison.positive?
              lead = scores[subject] - others.map { |arm| scores[arm] }.max
              return %w[tie margin_missed] if lead < @definition[:minimum_lead]
            end
            [{ 1 => 'win', 0 => 'tie', -1 => 'loss' }.fetch(comparison), nil]
          end

          def unassessed(reason:, **)
            { status: 'unassessed', reason: reason.to_s }
          end
        end
      end
    end
  end
end
