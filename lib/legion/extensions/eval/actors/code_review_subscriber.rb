# frozen_string_literal: true

return unless defined?(Legion::Extensions::Actors::Subscription)

module Legion
  module Extensions
    module Eval
      module Actor
        class CodeReviewSubscriber < Legion::Extensions::Actors::Subscription
          include Legion::Logging::Helper

          QUEUE = Legion::Extensions::Eval::Transport::Queues::CodeReview

          def runner_class = self.class
          def runner_function = 'action'
          def check_subtask? = true

          def action(payload = nil, **message)
            payload = message if payload.nil?
            log.debug 'operation=receive_code_review status=received'
            code = payload[:runner_code] || payload[:code]
            spec_code = payload[:spec_code] || ''
            context = payload[:context] || {}
            generation_id = payload[:generation_id]

            result = Legion::Extensions::Eval::Runners::CodeReview.review_generated(code: code, spec_code: spec_code, context: context)

            if defined?(Legion::Extensions::Eval::Transport::Messages::CodeReviewCompleted)
              Legion::Extensions::Eval::Transport::Messages::CodeReviewCompleted.new(
                result:        result,
                generation_id: generation_id
              ).publish
            end

            log.info "operation=receive_code_review verdict=#{result[:verdict]}"
            result
          rescue StandardError => e
            handle_exception(e, level: :warn, operation: :receive_code_review)
            { passed: false, verdict: 'reject', error: e.message }
          end
        end
      end
    end
  end
end
