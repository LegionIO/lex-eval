# frozen_string_literal: true

require 'legion/extensions/eval/helpers/agentic_review'

module Legion
  module Extensions
    module Eval
      module Runners
        module AgenticReview
          extend self

          include Legion::Logging::Helper

          REVIEW_SCHEMA = Legion::Extensions::Eval::Helpers::AgenticReview::REVIEW_SCHEMA

          def review_output(input:, output:, review_prompt: nil, model: nil, provider: nil, **)
            log.debug 'operation=review_output status=received'
            Legion::Extensions::Eval::Helpers::AgenticReview.new.review_output(
              input: input, output: output, review_prompt: review_prompt, model: model, provider: provider, **
            )
          end

          def review_with_escalation(input:, output:, review_prompt: nil, model: nil, provider: nil, **)
            Legion::Extensions::Eval::Helpers::AgenticReview.new.review_with_escalation(
              input: input, output: output, review_prompt: review_prompt, model: model, provider: provider, **
            )
          end

          def review_experiment(input:, output_a:, output_b:, review_prompt: nil, model: nil, provider: nil, **)
            Legion::Extensions::Eval::Helpers::AgenticReview.new.review_experiment(
              input: input, output_a: output_a, output_b: output_b, review_prompt: review_prompt, model: model, provider: provider, **
            )
          end
        end
      end
    end
  end
end
