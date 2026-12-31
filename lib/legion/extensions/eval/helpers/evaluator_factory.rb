# frozen_string_literal: true

require 'legion/extensions/eval/helpers/template_loader'

module Legion
  module Extensions
    module Eval
      module Helpers
        class EvaluatorFactory
          def build(name, config = {})
            if config.empty?
              template = Legion::Extensions::Eval::Helpers::TemplateLoader.new.load_template(name.to_s)
              config = template if template
            end
            type = config[:type]&.to_sym || :llm_judge
            case type
            when :llm_judge then Legion::Extensions::Eval::Evaluators::LlmJudge.new(name: name, config: config)
            when :code then Legion::Extensions::Eval::Evaluators::CodeEvaluator.new(name: name, config: config)
            else raise ArgumentError, "unknown evaluator type: #{type}"
            end
          end
        end
      end
    end
  end
end
