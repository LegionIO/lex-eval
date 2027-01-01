# frozen_string_literal: true

require 'legion/extensions/eval/helpers/spec_runner'
require 'legion/extensions/eval/helpers/source_comparison'
require 'legion/extensions/eval/helpers/interface_evidence'

module Legion
  module Extensions
    module Eval
      class Client
        include Legion::Extensions::Eval::Runners::Evaluation
        include Legion::Extensions::Eval::Runners::Annotation
        include Legion::Extensions::Eval::Runners::AgenticReview
        include Legion::Extensions::Eval::Runners::Online
        include Legion::Extensions::Eval::Runners::CodeReview

        def initialize(db: nil, public_interface: nil, **opts)
          unless db.nil?
            raise ArgumentError,
                  'Select the original annotation database with Legion::Data::Local.setup(database: path), ' \
                  'then call AnnotationSchema.create_tables; db: is no longer accepted'
          end

          @annotation_database = Legion::Data::Local.db_path.dup.freeze if Legion::Extensions::Eval::Helpers::AnnotationSchema.ready?
          @opts = opts
          # The normal caller supplies a specific execution operation, not a trust flag.
          runner = opts[:spec_runner]
          raise ArgumentError, 'spec_runner must be an actual spec operation' unless runner.nil? || runner.is_a?(Legion::Extensions::Eval::Helpers::SpecRunner)

          @local_spec_runner = runner
          @measured_review_context = !runner.nil? && opts[:measured_review_context] == true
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

        # Constructing a local evaluator is a client API, not a fleet job.
        def build_evaluator(name, config = {})
          Legion::Extensions::Eval::Helpers::EvaluatorFactory.new.build(name, config)
        end

        def compare_fixtures(before:, candidate:, reference:, **)
          return @interface_comparison.compare(before: before, candidate: candidate, reference: reference) if @interface_comparison

          require 'legion/extensions/eval/helpers/fixture_comparison'

          comparison = Legion::Extensions::Eval::Helpers::FixtureComparison.new(measurements: @opts[:fixture_measurements])
          comparison.compare(before: before, candidate: candidate, reference: reference)
        end

        # Normal callers retain authorization; these pins bound the operation.
        def review_project(path:, sources:, context: {}, **)
          require 'legion/extensions/eval/helpers/project_review'

          Legion::Extensions::Eval::Helpers::ProjectReview.new(roots: @opts[:project_roots]).call(
            path: path, sources: sources, context: context
          )
        end

        def comparison_contract(method:, **)
          Legion::Extensions::Eval::Helpers::SourceComparison.contract(method: method)
        end

        def freeze_check_comparison(plan:, **)
          return { status: 'unassessed', reason: 'spec_operation_required' } if !@local_spec_runner && (!plan.is_a?(Hash) || plan[:schema_version] != 2)

          with_check_comparison { |comparison| comparison.freeze_plan(plan: plan) }
        end

        def evaluate_check_vector(plan_id:, arm_id:, case_id:, source:, execution_binding:, **)
          return { status: 'unassessed', reason: 'spec_operation_required' } unless @local_spec_runner

          with_check_comparison do |comparison|
            comparison.evaluate(plan_id: plan_id, arm_id: arm_id, case_id: case_id, source: source, execution_binding: execution_binding)
          end
        end

        def evaluate_check_observations(plan_id:, arm_id:, case_id:, observation_refs:, **)
          with_check_comparison do |comparison|
            comparison.evaluate_observations(plan_id: plan_id, arm_id: arm_id, case_id: case_id, observation_refs: observation_refs)
          end
        end

        def score_check_comparison(plan_id:, **)
          with_check_comparison { |comparison| comparison.score(plan_id: plan_id) }
        end

        def decide_check_comparison(plan_id:, reveal:, **)
          with_check_comparison { |comparison| comparison.decide(plan_id: plan_id, reveal: reveal) }
        end

        # Local only. The operator owns the file and pins its exact bytes before
        # admission. A proposed edit is never an input to this decision.
        def measurement_control(document:, case_id:, sources:, location:, choices:, measurement_id:, **)
          require 'legion/extensions/eval/helpers/measurement_control'

          Legion::Extensions::Eval::Helpers::MeasurementControl.resolve(
            document: document, case_id: case_id, sources: sources, location: location, choices: choices, measurement_id: measurement_id
          )
        end

        def with_check_comparison
          require 'legion/extensions/eval/helpers/check_comparison'

          @check_comparison ||= Legion::Extensions::Eval::Helpers::CheckComparison.new(
            root: @opts[:comparison_root], reader: @opts[:execution_reader], evaluator: self
          )
          yield @check_comparison
        rescue Legion::Extensions::Eval::Helpers::CheckComparisonError => e
          handle_exception(e, level: :warn, operation: :check_comparison)
          { status: 'unassessed', reason: e.reason }
        rescue SystemCallError, IOError => e
          handle_exception(e, level: :warn, operation: :check_comparison)
          { status: 'unassessed', reason: 'comparison_storage_unavailable' }
        end
      end
    end
  end
end
