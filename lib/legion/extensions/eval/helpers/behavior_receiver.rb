# frozen_string_literal: true

require 'digest/sha2'
require 'legion/extensions/eval/settings'
require 'legion/extensions/eval/helpers/behavior_contract'
require 'legion/extensions/eval/helpers/implementation_evidence'

module Legion
  module Extensions
    module Eval
      module Helpers
        # The selected managed adapter uses the existing named project owner.
        class BehaviorReceiver
          include Legion::Extensions::Helpers::Lex

          NEXT_ASSIGNMENT_COMMITMENTS = %i[
            construction_policy
            candidate_ref
            candidate_digest
            terminal_selection
            terminal_selection_ref
            terminal_selection_digest
          ].freeze

          def call(action:, scope_ref:, operation_id:, input_ref:, input_digest:, **)
            return declined(reason: :behavior_disabled) unless settings[:runners][:behavior][:enabled] == true

            dependency = Gem.loaded_specs['lex-developer']
            return declined(reason: :developer_custody_unavailable) unless dependency && dependency.version >= Gem::Version.new('0.1.7')

            require 'legion/extensions/developer/helpers/project_request'
            return declined(reason: :evaluator_unavailable) unless settings[:comparison_root].is_a?(String) && settings[:comparison_root].start_with?('/')

            @context = Legion::Context.current_task_context
            return declined(reason: :native_task_context_unavailable) unless @context.is_a?(Hash)

            @dependency_version = dependency.version
            @owner = custody_owner
            @schema = Legion::Extensions::Developer::Helpers::ProjectSchema
            @scope_ref = scope_ref
            @operation_id = operation_id
            @input_ref = input_ref
            @input_digest = input_digest
            resolved = resolve_current(action: action)
            return resolved unless resolved[:success]

            @state = @owner.effect(scope_ref: scope_ref, operation_id: operation_id, task_context: @context)
            return declined(reason: @state[:reason]) unless @state[:success]
            return complete_return(state: @state) if @state[:state] == :completed
            return reconcile if @state[:state] != :absent

            @state = transition(state: :admitted, payload: evidence(material: nil))
            return declined(reason: @state[:reason]) unless @state[:success]

            artifact = perform(action: action)
            bytes = Legion::Extensions::Eval::Helpers::ComparisonCodec.encode(value: artifact)
            material = @owner.commit_material(scope_ref: scope_ref, operation_id: operation_id, role: @slot[:role], bytes: bytes,
                                              expected_absence: @slot[:expected_absence], task_context: @context)
            return declined(reason: material[:reason] || :material_publication_unconfirmed) unless material[:success]

            submit_material(material: material)
          end

          def transition(state:, payload:, **)
            @owner.commit_effect(scope_ref: @scope_ref, operation_id: @operation_id, input_digest: @input_digest,
                                 expected_state: @state[:state], state: state, payload: payload, task_context: @context,
                                 expected_generation: @state[:generation], expected_receipt_digest: @state[:transition_digest])
          end

          def custody_owner(**)
            fleet = Legion::Extensions::Developer::Helpers::ProjectRequest
            return fleet unless @dependency_version >= Gem::Version.new('0.1.12')

            require 'legion/extensions/developer/helpers/local_project_request'
            local = Legion::Extensions::Developer::Helpers::LocalProjectRequest
            local.local_candidate?(task_context: @context) ? local : fleet
          end

          def resolve_current(action:, **)
            resolved = @owner.resolve_assignment(scope_ref: @scope_ref, operation_id: @operation_id, input_ref: @input_ref,
                                                 input_digest: @input_digest, action: action, task_context: @context)
            return declined(reason: resolved[:reason]) unless resolved[:success]

            @assignment = resolved[:assignment]
            request = @owner.resolve_request(project_ref: @assignment[:project_ref], request_ref: @assignment[:request_ref], task_context: @context)
            valid = request[:success] && request[:request_revision] == @assignment[:request_revision] &&
                    request[:request_digest] == @assignment[:request_digest]
            return declined(reason: :request_revision_mismatch) unless valid

            @request = request[:request]
            slots = @assignment[:outputs].values.select { |output| output[:role] == 'assessment' }
            return declined(reason: :assessment_output_unavailable) unless slots.size == 1

            @slot = slots.first
            { success: true }
          end

          def evidence(material:, **)
            { schema: 1, action: @assignment[:action], destination: @assignment[:destination],
              request: { tenant_id: @context[:tenant_id], project_ref: @assignment[:project_ref], request_ref: @assignment[:request_ref],
                         request_revision: @assignment[:request_revision], request_digest: @assignment[:request_digest] },
              input: { reference: @input_ref, digest: @input_digest },
              effect: { kind: 'material', identity: material && material[:reference], task_id: @context[:task_id],
                        root_task_id: @context[:master_id] || @context[:task_id] },
              observed_result: material ? material.slice(:success, :reference, :digest, :byte_length) : {} }
          end

          def submit_material(material:, **)
            payload = evidence(material: material)
            @state = transition(state: :submitted, payload: payload)
            return declined(reason: @state[:reason]) unless @state[:success]

            finish_material(material: material, payload: payload)
          end

          def reconcile(**)
            if @state[:state] == :submitted
              receipt = @state[:receipt]
              return declined(reason: :material_publication_unconfirmed) unless receipt && receipt[:payload][:observed_result].is_a?(Hash)

              return finish_material(material: receipt[:payload][:observed_result], payload: receipt[:payload])
            end
            return declined(reason: :assessment_reconciliation_required) unless %i[admitted uncertain].include?(@state[:state])
            return declined(reason: :output_recovery_unavailable) unless @dependency_version >= Gem::Version.new('0.1.8')

            actual = @owner.read_material(scope_ref: @scope_ref, operation_id: @operation_id, reference: @slot[:reference], digest: nil,
                                          role: @slot[:role], task_context: @context)
            return declined(reason: actual[:reason] || :material_publication_unconfirmed) unless actual[:success]

            submit_material(material: actual.slice(:success, :reference, :digest, :byte_length))
          end

          def finish_material(material:, payload:, **)
            read = read_assessment(material: material)
            return declined(reason: read[:reason] || :assessment_material_unavailable) unless read[:success]

            @state = transition(state: :completed, payload: payload)
            return declined(reason: @state[:reason]) unless @state[:success]

            complete_return(state: @state)
          end

          def read_assessment(material:, **)
            return { success: false, reason: :assessment_material_mismatch } unless material[:reference] == @slot[:reference]

            read = @owner.read_material(scope_ref: @scope_ref, operation_id: @operation_id, reference: material[:reference], digest: material[:digest],
                                        role: @slot[:role], task_context: @context)
            return read unless read[:success]

            valid = read[:digest] == material[:digest] && read[:material].is_a?(String) && read[:material].bytesize == material[:byte_length] &&
                    Digest::SHA256.hexdigest(read[:material]) == material[:digest]
            valid ? read : { success: false, reason: :assessment_material_mismatch }
          end

          def perform(action:, **)
            key = Legion::Extensions::Eval::Helpers::ComparisonCodec.digest(
              value: { tenant_id: @context[:tenant_id], scope_ref: @assignment[:scope_ref], operation_id: @assignment[:operation_id] }
            )
            contract = Legion::Extensions::Eval::Helpers::BehaviorContract.new(
              root: File.join(settings[:comparison_root], key), reader: method(:read_reference), limits: settings[:behavior],
              operation_id: @operation_id, input_digest: @input_digest
            )
            if action == 'freeze_checks'
              definition = read_reference(reference: { reference: @assignment[:definition_ref], digest: @assignment[:definition_digest] }, expectation: {})
              return { status: 'unassessed', reason: 'definition_unavailable' } unless definition

              value = json_load(definition[:material])
              return { status: 'unassessed', reason: 'invalid_definition' } unless value.is_a?(Hash)

              result = contract.freeze_checks(definition: value, verifier: value[:verifier_ref])
              return result unless result[:status] == 'sealed'

              contract.read(reference: result[:evaluator_ref])[:payload].merge(status: 'sealed', native_record_digest: result[:evaluator_digest])
            else
              contract.grade(evaluator_ref:      { reference: @assignment[:evaluator_ref], digest: @assignment[:evaluator_digest] },
                             implementation_ref: { reference: @assignment[:implementation_ref], digest: @assignment[:implementation_digest] },
                             observation_refs:   @assignment[:observation_refs])
            end
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :read_behavior_definition)
            { status: 'unassessed', reason: 'invalid_definition' }
          end

          def read_reference(reference:, expectation:, **)
            return unless reference.is_a?(Hash) && reference[:reference].is_a?(String) && reference[:digest].is_a?(String)

            name = reference[:reference]
            declaration, producer = declared_material(reference: name)
            return unless declaration && declaration[:role].is_a?(String)

            value = @owner.read_material(scope_ref: @scope_ref, operation_id: @operation_id, reference: name, digest: reference[:digest],
                                         role: declaration[:role], task_context: @context)
            return unless value[:success]

            value = value.merge(scope_ref: @assignment[:scope_ref])
            value = authored_material(value: value, producer: producer) if producer
            return unless value
            return unless expectation.all? { |key, expected| value[key] == expected }

            value
          end

          def declared_material(reference:, **)
            declaration = @request.fetch(:materials, []).find { |item| item[:reference] == reference }
            producer = @request[:operations].find { |_id, operation| operation[:outputs].values.any? { |output| output[:reference] == reference } }
            declaration ||= producer && producer.last[:outputs].values.find { |output| output[:reference] == reference }
            [declaration, producer]
          end

          def authored_material(value:, producer:, **)
            state = @owner.effect(scope_ref: @scope_ref, operation_id: producer.first.to_s, task_context: @context)
            payload = state[:receipt] && state[:receipt][:payload]
            observed = payload && payload[:observed_result]
            valid = state[:success] && state[:state] == :completed && observed.is_a?(Hash) &&
                    ((observed[:reference] == value[:reference] && observed[:digest] == value[:digest]) ||
                     linked_material?(value: value, observed: observed, producer: producer, payload: payload))
            return unless valid

            value = value.merge(operation_id: producer.first.to_s, input_digest: payload[:input][:digest])
            value[:native_task_ref] = payload[:effect][:task_id]
            value[:record_kind] = 'behavior_definition' if freeze_function?(function_id: payload[:destination][:function_id])
            value
          end

          def linked_material?(value:, observed:, producer:, payload:, **)
            return false if observed[:reference] == value[:reference]

            declaration, = declared_material(reference: observed[:reference])
            return false unless declaration

            record = @owner.read_material(scope_ref: @scope_ref, operation_id: @operation_id, reference: observed[:reference], digest: observed[:digest],
                                          role: declaration[:role], task_context: @context)
            return false unless record[:success] && record[:material].is_a?(String) && Digest::SHA256.hexdigest(record[:material]) == observed[:digest]

            receipt = json_load(record[:material])
            return false unless receipt.is_a?(Hash)
            unless receipt[:kind].to_s == 'external_prediction'
              return Legion::Extensions::Eval::Helpers::ImplementationEvidence.new(
                assignment: @assignment, request: @request, task_context: @context, input_bytes: settings[:behavior][:input_bytes]
              ).valid?(candidate_material: record, material: value, producer: producer, effect: payload)
            end

            (receipt[:output_ref] == value[:reference] && receipt[:output_digest] == value[:digest]) ||
              (receipt[:consumption_ref] == value[:reference] && receipt[:consumption_digest] == value[:digest])
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :read_managed_material_commitment)
            false
          end

          def freeze_function?(function_id:, **)
            function = Legion::Data::Model::Function[function_id]
            function && function.name == 'freeze_checks' && function.runner&.namespace == 'Legion::Extensions::Eval::Runners::Behavior'
          end

          def complete_return(state:, **)
            receipt = state[:receipt]
            return declined(reason: :assessment_receipt_unavailable) unless receipt && receipt[:payload][:observed_result].is_a?(Hash)

            effect = receipt[:payload][:effect]
            valid = effect.is_a?(Hash) && effect[:task_id] == @context[:task_id] && effect[:root_task_id] == (@context[:master_id] || @context[:task_id])
            return declined(reason: :effect_conflict).merge(effect: receipt) unless valid

            material = receipt[:payload][:observed_result]
            original = read_assessment(material: material)
            return declined(reason: original[:reason]).merge(effect: receipt) unless original[:success]

            artifact = json_load(original[:material])
            return declined(reason: :invalid_assessment).merge(effect: receipt) unless artifact.is_a?(Hash)

            outcome = artifact[:verdict] || artifact[:status] || 'unassessed'
            result = { success: true, status: 'task.completed', outcome: outcome, effect: receipt,
                       scope_ref: @scope_ref, operation_id: @operation_id, input_ref: @input_ref, input_digest: @input_digest }
                     .merge(@assignment.slice(*NEXT_ASSIGNMENT_COMMITMENTS))
            result = if @assignment[:action] == 'freeze_checks'
                       result.merge(evaluator_ref: material[:reference], evaluator_digest: material[:digest])
                     else
                       result.merge(assessment_ref: material[:reference], assessment_digest: material[:digest],
                                    assessment_status: artifact[:assessment_status], verdict: artifact[:verdict]).compact
                     end
            return result unless @assignment[:next_stage]

            following = prepare_next(receipt: receipt, assessment: material)
            return result.merge(next: following[:next]) if following[:success]

            result.merge(success: false, status: 'task.failed', reason: following[:reason])
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :read_committed_assessment)
            declined(reason: :invalid_assessment).merge(effect: receipt)
          end

          def prepare_next(receipt:, assessment:, **)
            declaration = next_declaration
            return { success: false, reason: :next_assignment_unavailable } unless declaration

            operation = declaration[:operation]
            dependency = Gem.loaded_specs['lex-tasker']
            return { success: false, reason: :next_binding_unavailable } unless dependency && dependency.version >= Gem::Version.new('0.4.17')

            require 'legion/extensions/tasker/runners/task_manager'
            proof = Legion::Extensions::Tasker::Runners::TaskManager.next_assignment(
              task_id: @context[:task_id], function_id: operation[:destination][:function_id]
            )
            return proof unless proof[:success]

            return { success: false, reason: :next_binding_unavailable } unless valid_next?(proof: proof, operation: operation)

            commit_next(receipt: receipt, assessment: assessment, selected: declaration[:selected], operation: operation, slot: declaration[:slot])
          end

          def commit_next(receipt:, assessment:, selected:, operation:, slot:, **)
            value = operation.except(:input_ref, :materials).merge(
              schema: 1, project_ref: @assignment[:project_ref], request_ref: @assignment[:request_ref],
              request_revision: @assignment[:request_revision], request_digest: @assignment[:request_digest], scope_ref: @scope_ref,
              operation_id: selected, output_scope: @scope_ref, predecessor_effect_ref: receipt[:reference], predecessor_effect_digest: receipt[:digest]
            ).merge(next_assignment_commitments(assessment: assessment))
            material = @owner.commit_material(scope_ref: @scope_ref, operation_id: @operation_id, role: slot[:role],
                                              bytes: @schema.bytes(value: value), expected_absence: true, task_context: @context)
            return material unless material[:success]

            { success: true, next: { scope_ref: @scope_ref, operation_id: selected, input_ref: material[:reference], input_digest: material[:digest] } }
          rescue Legion::Extensions::Developer::Helpers::ProjectSchema::Invalid => e
            handle_exception(e, level: :warn, operation: :prepare_assessment_successor)
            { success: false, reason: e.reason }
          end

          def next_assignment_commitments(assessment:, **)
            commitments = @assignment.slice(*NEXT_ASSIGNMENT_COMMITMENTS)
            return commitments.merge(evaluator_ref: assessment[:reference], evaluator_digest: assessment[:digest]) if @assignment[:action] == 'freeze_checks'

            commitments.merge(assessment_ref: assessment[:reference], assessment_digest: assessment[:digest])
          end

          def valid_next?(proof:, operation:, **)
            edge = proof[:relationship]
            binding = @context[:entry_binding]
            binding.is_a?(Hash) && proof[:entry_binding] == binding && proof[:graph_revision] == binding[:graph_revision] &&
              proof[:task_id] == @context[:task_id] && proof[:tenant_id] == @context[:tenant_id] && proof[:chain_id] == @context[:chain_id] &&
              edge.is_a?(Hash) && edge[:trigger_id] == @context[:function_id] && edge[:action_id] == operation[:destination][:function_id]
          end

          def next_declaration(**)
            selected = @assignment[:next_stage]
            return unless selected.is_a?(String) && selected != @operation_id

            operation = @request[:operations][selected.to_sym]
            slot = @assignment[:outputs][:next_input]
            valid = operation.is_a?(Hash) && slot.is_a?(Hash) && slot[:role] == 'assignment' && slot[:expected_absence] == true &&
                    slot[:reference] == operation[:input_ref] && operation.dig(:destination, :function_id).is_a?(Integer)
            { selected: selected, operation: operation, slot: slot } if valid
          end

          def declined(reason:, **)
            log.warn "operation=managed_behavior status=declined reason=#{reason}"
            { success: false, status: 'task.failed', outcome: 'declined', reason: reason }
          end
        end
      end
    end
  end
end
