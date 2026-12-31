# frozen_string_literal: true

require 'legion/extensions/eval/runners/evaluation'

module Legion
  module Extensions
    module Eval
      module Helpers
        class OnlineEvaluation
          include Legion::Logging::Helper
          include Legion::Settings::Helper
          include Legion::Extensions::Eval::Runners::Evaluation

          def evaluate_response(response:, evaluators: nil, sample_rate: 1.0, **)
            log.debug 'operation=evaluate_response status=received'
            evaluator_names = evaluators || configured_evaluators
            effective_rate  = sample_rate || configured_sample_rate

            return { evaluated: false, reason: :sampled_out, sampled: false } unless rand < effective_rate

            scores = {}
            evaluator_names.each do |name|
              scores[name.to_sym] = run_single_evaluator(name, response)
            end

            log.info "operation=evaluate_response count=#{scores.size}"
            { evaluated: true, scores: scores, sampled: true }
          rescue StandardError => e
            handle_exception(e, level: :warn, operation: :evaluate_response)
            { evaluated: false, reason: :error, error: e.message, sampled: true }
          end

          def run_single_evaluator(name, response)
            loader = Legion::Extensions::Eval::Helpers::TemplateLoader.new
            config = loader.load_template(name.to_s) || {}
            result = run_evaluation(
              evaluator_name:   name,
              evaluator_config: config,
              inputs:           [{ input: response[:input] || '', output: response[:output] || '' }]
            )
            result.dig(:summary, :avg_score)
          rescue StandardError => e
            handle_exception(e, level: :warn, operation: :run_single_evaluator)
            nil
          end

          def configured_evaluators
            Legion::Settings[:eval][:online][:evaluators]
          end

          def configured_sample_rate
            Legion::Settings[:eval][:online][:sample_rate]
          end
        end
      end
    end
  end
end
