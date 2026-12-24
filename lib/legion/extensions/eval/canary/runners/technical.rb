# frozen_string_literal: true

require 'legion/extensions/eval/canary/helpers/findings'

module Legion
  module Extensions
    module Eval
      module Canary
        module Runners
          module Technical
            include Legion::Extensions::Helpers::Lex
            extend Legion::Extensions::Definitions

            definition :evaluate_change,
                       desc:        'Evaluate the recorded required checks for one GitHub revision',
                       mcp_exposed: false,
                       inputs:      {
                         repository: { type: :string, required: true },
                         events:     { type: :array, required: true }
                       },
                       outputs:     {
                         success: { type: :boolean }, status: { type: :string }, verified: { type: :boolean },
                         evidence_id: { type: :string }, checks: { type: :object }, score: { type: :number },
                         origin_status: { type: :string }
                       }

            def evaluate_change(repository:, events:, task_id: nil, **)
              Legion::Extensions::Eval::Canary::Helpers::Findings.new.assess(
                repository: repository, events: events, task_id: task_id, context: Legion::Context.current_task_context
              )
            end
          end
        end
      end
    end
  end
end
