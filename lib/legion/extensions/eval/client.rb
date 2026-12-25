# frozen_string_literal: true

require 'legion/extensions/eval/helpers/spec_runner'
require 'legion/extensions/eval/helpers/source_comparison'
require 'legion/extensions/eval/helpers/interface_evidence'

module Legion
  module Extensions
    module Eval
      class Client
        include Runners::Evaluation
        include Runners::Annotation
        include Runners::AgenticReview
        include Runners::Online
        include Runners::CodeReview

        def initialize(db: nil, public_interface: nil, **opts)
          @db = db
          @opts = opts
          # Only the local constructor can opt in. Job arguments never grant execution.
          @measured_review_context = opts[:trusted_specs] == true && opts[:measured_review_context] == true
          if opts[:trusted_specs] == true
            @local_spec_runner = Legion::Extensions::Eval::Helpers::SpecRunner.new(
              evidence: opts[:spec_evidence] == true || @measured_review_context, source_snapshot: opts[:source_snapshot]
            )
          end
          measured = opts[:comparison] == Legion::Extensions::Eval::Helpers::SourceComparison::MEASURED
          return if public_interface.nil? && !measured

          require 'legion/extensions/eval/helpers/public_interface_comparison'

          comparator = if measured
                         require 'legion/extensions/eval/helpers/measured_interface_comparison'
                         Legion::Extensions::Eval::Helpers::MeasuredInterfaceComparison
                       else
                         Legion::Extensions::Eval::Helpers::PublicInterfaceComparison
                       end
          @interface_comparison = comparator.new(public_interface: public_interface, measurements: opts[:fixture_measurements],
                                                 measurement_id: opts[:measurement_id], retain_checks: opts[:retain_checks])
        end

        def technical_findings(tenant_id:, since:, limit:, independent_only: false, **)
          require 'legion/extensions/eval/canary/helpers/findings'

          Legion::Extensions::Eval::Canary::Helpers::Findings.new.read(
            tenant_id: tenant_id, since: since, limit: limit, independent_only: independent_only
          )
        end

        def compare_fixtures(before:, candidate:, reference:, **)
          return @interface_comparison.compare(before: before, candidate: candidate, reference: reference) if @interface_comparison

          require 'legion/extensions/eval/helpers/fixture_comparison'

          comparison = Legion::Extensions::Eval::Helpers::FixtureComparison.new(measurements: @opts[:fixture_measurements])
          comparison.compare(before: before, candidate: candidate, reference: reference)
        end

        # Only trusted host construction grants project/spec execution capability.
        def review_project(path:, sources:, context: {}, **)
          return { success: false, verdict: 'reject', reason: :trusted_project_required } unless @opts[:trusted_specs] == true

          require 'legion/extensions/eval/helpers/project_review'

          Legion::Extensions::Eval::Helpers::ProjectReview.new(roots: @opts[:project_roots]).call(
            path: path, sources: sources, context: context
          )
        end

        def comparison_contract(method:, **)
          Legion::Extensions::Eval::Helpers::SourceComparison.contract(method: method)
        end

        # Local only. The operator owns the file and pins its exact bytes before
        # admission. A proposed edit is never an input to this decision.
        def measurement_control(document:, case_id:, sources:, location:, choices:, measurement_id:, **)
          require 'legion/extensions/eval/helpers/measurement_control'

          Legion::Extensions::Eval::Helpers::MeasurementControl.resolve(
            document: document, case_id: case_id, sources: sources, location: location, choices: choices, measurement_id: measurement_id
          )
        end
      end
    end
  end
end
