# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Eval
      extend Legion::Settings::Helper

      def self.default_settings(**)
        {
          review: {
            minimum_confidence:      0.5,
            light_review_confidence: 0.6,
            auto_approve_confidence: 0.9,
            experiment_tie_margin:   0.05
          }
        }
      end
    end
  end
end

# Standalone clients and Mind Growth can load the runners before host discovery.
Legion::Settings.get.load_module_settings(extensions: { eval: Legion::Extensions::Eval.default_settings })
