# frozen_string_literal: true

require 'legion/extensions/eval/helpers/behavior_surface'
require 'legion/extensions/eval/helpers/behavior_receiver'

module Legion
  module Extensions
    module Eval
      module Runners
        module Behavior
          include Legion::Extensions::Helpers::Lex
          extend Legion::Extensions::Definitions
          extend Legion::Extensions::Eval::Helpers::BehaviorSurface

          definition :freeze_checks,
                     desc: 'Freeze independent criteria from immutable assigned material',
                     inputs: { scope_ref: { type: :string, required: true }, operation_id: { type: :string, required: true },
                               input_ref: { type: :string, required: true }, input_digest: { type: :string, required: true } },
                     outputs: { success: { type: :boolean }, status: { type: :string }, outcome: { type: :string },
                                reason: { type: :string }, scope_ref: { type: :string }, operation_id: { type: :string },
                                input_ref: { type: :string }, input_digest: { type: :string },
                                construction_policy: { type: :string }, candidate_ref: { type: :string }, candidate_digest: { type: :string },
                                terminal_selection: { type: :string }, terminal_selection_ref: { type: :string },
                                terminal_selection_digest: { type: :string },
                                evaluator_ref: { type: :string }, evaluator_digest: { type: :string }, effect: { type: :hash }, next: { type: :hash } },
                     remote_invocable: true, mcp_exposed: false, idempotent: true

          def freeze_checks(scope_ref:, operation_id:, input_ref:, input_digest:, **)
            Legion::Extensions::Eval::Helpers::BehaviorReceiver.new.call(
              action: 'freeze_checks', scope_ref: scope_ref, operation_id: operation_id, input_ref: input_ref, input_digest: input_digest
            )
          end

          definition :grade,
                     desc: 'Assess original observations against an independently frozen definition',
                     inputs: { scope_ref: { type: :string, required: true }, operation_id: { type: :string, required: true },
                               input_ref: { type: :string, required: true }, input_digest: { type: :string, required: true } },
                     outputs: { success: { type: :boolean }, status: { type: :string }, outcome: { type: :string },
                                reason: { type: :string }, scope_ref: { type: :string }, operation_id: { type: :string },
                                input_ref: { type: :string }, input_digest: { type: :string },
                                assessment_status: { type: :string }, verdict: { type: :string },
                                construction_policy: { type: :string }, candidate_ref: { type: :string }, candidate_digest: { type: :string },
                                terminal_selection: { type: :string }, terminal_selection_ref: { type: :string },
                                terminal_selection_digest: { type: :string },
                                assessment_ref: { type: :string }, assessment_digest: { type: :string }, effect: { type: :hash }, next: { type: :hash } },
                     remote_invocable: true, mcp_exposed: false, idempotent: true

          def grade(scope_ref:, operation_id:, input_ref:, input_digest:, **)
            Legion::Extensions::Eval::Helpers::BehaviorReceiver.new.call(
              action: 'grade', scope_ref: scope_ref, operation_id: operation_id, input_ref: input_ref, input_digest: input_digest
            )
          end
        end
      end
    end
  end
end
