# frozen_string_literal: true

require 'legion/extensions/eval/helpers/spec_runner'

module Legion
  module Extensions
    module Eval
      class Client
        include Runners::Evaluation
        include Runners::Annotation
        include Runners::AgenticReview
        include Runners::Online
        include Runners::CodeReview

        def initialize(db: nil, **opts)
          @db = db
          @opts = opts
          # Only the local constructor can opt in. Job arguments never grant execution.
          @local_spec_runner = Legion::Extensions::Eval::Helpers::SpecRunner.new if opts[:trusted_specs] == true
        end

        def technical_findings(tenant_id:, since:, limit:, **)
          require 'legion/extensions/eval/canary/helpers/findings'

          Legion::Extensions::Eval::Canary::Helpers::Findings.new.read(tenant_id: tenant_id, since: since, limit: limit)
        end

        def compare_fixtures(before:, candidate:, reference:, **)
          require 'legion/extensions/eval/helpers/fixture_comparison'

          comparison = Legion::Extensions::Eval::Helpers::FixtureComparison.new(measurements: @opts[:fixture_measurements])
          comparison.compare(before: before, candidate: candidate, reference: reference)
        end
      end
    end
  end
end
