# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Eval
      extend Legion::Settings::Helper

      def self.default_settings(**)
        {
          enabled:         true,
          comparison_root: nil,
          behavior:        { max_cases: 128, input_bytes: 1_048_576, record_bytes: 4_194_304 },
          runners:         { behavior: { enabled: true, remote_invocable: true } },
          canary:          { enabled: true, history_limit: 512, title_bytes: 200 },
          comparison:      { max_arms: 16, max_cases: 128, input_bytes: 1_048_576, record_bytes: 4_194_304 },
          review:          {
            spec_timeout_seconds:    30,
            spec_output_bytes:       1_048_576,
            project_input_bytes:     5_242_880,
            project_file_limit:      512,
            minimum_confidence:      0.5,
            light_review_confidence: 0.6,
            auto_approve_confidence: 0.9,
            experiment_tie_margin:   0.05
          }
        }
      end

      # Online evaluation predates the extensions.eval tree. Preserve its
      # published root and explicit disable setting without creating an alias.
      def self.online_default_settings(**)
        { enabled: true, evaluators: %w[toxicity], sample_rate: 1.0 }
      end
    end
  end
end

# Standalone clients and Mind Growth can load the runners before host discovery.
Legion::Settings.get.load_module_settings(extensions: { eval: Legion::Extensions::Eval.default_settings })
Legion::Settings.get.load_module_settings(eval: { online: Legion::Extensions::Eval.online_default_settings })
