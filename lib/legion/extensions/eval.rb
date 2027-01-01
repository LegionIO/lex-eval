# frozen_string_literal: true

require 'legion/extensions/eval/version'
require 'legion/extensions/eval/settings'
require 'legion/extensions/eval/evaluators/base'
require 'legion/extensions/eval/evaluators/llm_judge'
require 'legion/extensions/eval/evaluators/code_evaluator'
require 'legion/extensions/eval/evaluators/security_evaluator'
require 'legion/extensions/eval/helpers/template_loader'
require 'legion/extensions/eval/helpers/annotation_schema'
require 'legion/extensions/eval/helpers/guardrails'
require 'legion/extensions/eval/runners/evaluation'
require 'legion/extensions/eval/runners/annotation'
require 'legion/extensions/eval/runners/agentic_review'
require 'legion/extensions/eval/runners/online'
require 'legion/extensions/eval/runners/code_review'
require 'legion/extensions/eval/canary'
require 'legion/extensions/eval/client'

if defined?(Legion::Transport::Exchange)
  require 'legion/extensions/eval/transport/exchanges/codegen'
  require 'legion/extensions/eval/transport/queues/code_review'
  require 'legion/extensions/eval/transport/messages/code_review_requested'
  require 'legion/extensions/eval/transport/messages/code_review_completed'
end

require 'legion/extensions/eval/actors/code_review_subscriber'

module Legion
  module Extensions
    module Eval
      extend Legion::Extensions::Core if defined?(Legion::Extensions::Core)

      def self.remote_invocable?(**)
        false
      end

      def self.data_required?(**)
        settings[:runners][:behavior][:enabled] == true
      end
    end
  end
end

if defined?(Legion::LLM::Hooks)
  require 'legion/extensions/eval/helpers/guardrails'
  Legion::Extensions::Eval::Helpers::Guardrails.register_hooks!
end
