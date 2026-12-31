# frozen_string_literal: true

require 'legion/extensions/eval/helpers/online_evaluation'

module Legion
  module Extensions
    module Eval
      module Runners
        module Online
          extend self
          include Legion::Logging::Helper

          def evaluate_response(response:, evaluators: nil, sample_rate: 1.0, **)
            log.debug 'operation=evaluate_response status=received'
            Legion::Extensions::Eval::Helpers::OnlineEvaluation.new.evaluate_response(
              response: response, evaluators: evaluators, sample_rate: sample_rate, **
            )
          end
        end
      end
    end
  end
end
