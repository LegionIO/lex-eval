# frozen_string_literal: true

require 'legion/extensions/actors/subscription'

module Legion
  module Extensions
    module Eval
      module Actor
        class Online < Legion::Extensions::Actors::Subscription
          EXCHANGE = 'llm.response'
          QUEUE    = 'eval.online'

          def runner_class
            Legion::Extensions::Eval::Runners::Online
          end

          def runner_function
            'evaluate_response'
          end

          def check_subtask?
            false
          end

          def generate_task?
            false
          end

          def use_runner?
            false
          end

          # The existing cop flags every enabled? definition, including a pure
          # settings predicate. This performs no I/O or service readiness probe.
          def enabled? # rubocop:disable Legion/Extension/ActorEnabledSideEffects
            super && Legion::Settings[:eval][:online][:enabled] == true
          end
        end
      end
    end
  end
end
