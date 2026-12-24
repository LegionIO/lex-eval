# frozen_string_literal: true

require 'legion/extensions/eval/settings'

module Legion
  module Extensions
    module Eval
      # Only this opt-in component subscribes to technical events. The parent
      # retains its local-only policy, including the generated-code reviewer.
      module Canary
        extend Legion::Extensions::Core if Legion::Extensions.const_defined?(:Core, false)

        def self.remote_invocable?(**) = true
        def self.mcp_tools?(**) = false

        # The parent has no default switch. Only the canary requires an explicit opt-in.
        def self.data_required?(**)
          config = Legion::Extensions::Eval.settings
          config.is_a?(Hash) && config.fetch(:enabled, true) == true && config[:canary].is_a?(Hash) && config[:canary][:enabled] == true
        end
      end
    end
  end
end
