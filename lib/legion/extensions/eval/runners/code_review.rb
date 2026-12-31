# frozen_string_literal: true

require 'legion/extensions/eval/helpers/code_review'

module Legion
  module Extensions
    module Eval
      module Runners
        module CodeReview
          extend self

          include Legion::Logging::Helper

          PINNED_ROUTE_KEYS = Legion::Extensions::Eval::Helpers::CodeReview::PINNED_ROUTE_KEYS
          PINNED_CONTROL_KEYS = Legion::Extensions::Eval::Helpers::CodeReview::PINNED_CONTROL_KEYS

          def review_generated(code:, spec_code:, context: {}, review_k: nil, review_models: nil, **extra)
            log.debug 'operation=review_generated status=received'
            Legion::Extensions::Eval::Helpers::CodeReview.new(
              spec_runner: @local_spec_runner, measured_review_context: @measured_review_context
            ).review_generated(code: code, spec_code: spec_code, context: context, review_k: review_k, review_models: review_models, **extra)
          end

          def evaluate_behavior(code:, spec_code:, **)
            Legion::Extensions::Eval::Helpers::CodeReview.new(spec_runner: @local_spec_runner).evaluate_behavior(code: code, spec_code: spec_code, **)
          end
        end
      end
    end
  end
end
