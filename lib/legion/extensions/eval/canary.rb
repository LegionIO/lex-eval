# frozen_string_literal: true

module Legion
  module Extensions
    module Eval
      # Only this opt-in component subscribes to technical events. The parent
      # retains its local-only policy, including the generated-code reviewer.
      module Canary
        extend Legion::Extensions::Core if Legion::Extensions.const_defined?(:Core, false)

        def self.remote_invocable?(**) = true
        def self.mcp_tools?(**) = false
        # The opt-in job reads the host's existing task and relationship models.
        def self.data_required?(**) = Legion::Extensions::Eval.settings[:canary][:enabled] == true
      end
    end
  end
end
