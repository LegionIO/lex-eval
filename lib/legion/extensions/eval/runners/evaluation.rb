# frozen_string_literal: true

require 'legion/extensions/eval/helpers/evaluator_factory'

module Legion
  module Extensions
    module Eval
      module Runners
        module Evaluation
          extend self

          include Legion::Logging::Helper

          def run_evaluation(evaluator_name:, evaluator_config: {}, inputs: [], **)
            log.debug "operation=run_evaluation rows=#{inputs.size} status=received"
            evaluator = Legion::Extensions::Eval::Helpers::EvaluatorFactory.new.build(evaluator_name, evaluator_config)
            results = inputs.map.with_index do |row, idx|
              result = evaluator.evaluate(input: row[:input], output: row[:output], expected: row[:expected])
              result.merge(row_index: idx)
            end

            summary = {
              total:     results.size,
              passed:    results.count { |r| r[:passed] },
              failed:    results.count { |r| !r[:passed] },
              avg_score: results.empty? ? 0.0 : (results.sum { |r| r[:score] } / results.size).round(3)
            }

            log.info "operation=run_evaluation total=#{summary[:total]} passed=#{summary[:passed]} failed=#{summary[:failed]}"
            { success: true, evaluator: evaluator_name, results: results, summary: summary }
          end

          def list_evaluators(**)
            { success: true, evaluators: Legion::Extensions::Eval::Helpers::TemplateLoader.new.list_templates }
          end
        end
      end
    end
  end
end
