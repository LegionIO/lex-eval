# frozen_string_literal: true

require 'legion/logging'
require 'legion/settings/helper'
require 'legion/extensions/eval/helpers/project_snapshot'
require 'legion/extensions/eval/helpers/project_spec_runner'
require 'legion/extensions/eval/helpers/code_review'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Operation-approved, first-party projects only. This is not a code sandbox.
        class ProjectReview < Legion::Extensions::Eval::Helpers::CodeReview
          include Legion::Logging::Helper
          include Legion::Settings::Helper

          def initialize(roots:, **)
            super()
            @roots = roots
          end

          def call(path:, sources:, context: {}, **)
            @verification = @directory = nil
            unless context.is_a?(Hash)
              error = ArgumentError.new('review context must be a hash')
              handle_exception(error, level: :warn, operation: :review_project_validation)
              return rejected(reason: :invalid_project, error: error.message)
            end
            return rejected(reason: :local_exec_unavailable) unless local_exec?
            return rejected(reason: :project_specs_required) unless Legion::Settings.dig(:codegen, :self_generate, :validation, :run_specs) == true

            begin
              @snapshot = Legion::Extensions::Eval::Helpers::ProjectSnapshot.new(
                path: path, sources: sources, roots: @roots, limits: settings[:review]
              )
            rescue ArgumentError => e
              handle_exception(e, level: :warn, operation: :review_project_validation)
              return rejected(reason: :invalid_project, error: e.message)
            end
            @reviews = {}
            return result(success: false, verdict: 'reject', reason: :source_preflight_failed) unless preflight?

            @snapshot.stage do |directory|
              @directory = directory
              @verification = immutable(value: Legion::Extensions::Exec::Runners::Bundler.verify_project(path: directory))
              unless @verification.is_a?(Hash) && @verification[:success] == true
                return result(success: false, verdict: 'revise', reason: :project_verification_failed)
              end
              return result(success: false, verdict: 'reject', reason: :stale_project) unless current?

              review_sources(context: context)
            end
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :review_project)
            rejected(reason: :invalid_project, error: e.message)
          end

          def local_exec?
            # Exposure settings do not authorize or prohibit this local operation.
            defined?(Legion::Extensions::Exec::Runners::Bundler) &&
              Legion::Extensions::Exec::Runners::Bundler.respond_to?(:verify_project) &&
              Legion::Extensions::Exec.settings[:enabled] == true
          end

          def preflight?
            @snapshot.sources.map do |path, code|
              syntax = check_syntax(code, nil)
              security = check_security(code)
              @reviews[path] = { passed: syntax[:passed] && security[:passed], stages: { syntax: syntax, security: security } }
              @reviews[path][:passed]
            end.all?
          end

          def current?
            @snapshot.current? && @snapshot.staged_current?(directory: @directory)
          end

          def review_sources(context:, **)
            @snapshot.sources.each do |path, code|
              runner = Legion::Extensions::Eval::Helpers::ProjectSpecRunner.new(
                snapshot: @snapshot, directory: @directory, target: path, verification: @verification
              )
              measured = context.except(:project_source_context, :native_project_measurement,
                                        'project_source_context', 'native_project_measurement').merge(
                                          project_source_context:     @snapshot.sibling_sources(except: path),
                                          native_project_measurement: { project_sha256: @snapshot.project_sha256, verification: @verification }
                                        )
              review = review_project_file(code: code, context: measured, runner: runner)
              @reviews[path] = review.except(:code, :spec_code)
              return result(success: false, verdict: 'reject', reason: :stale_project) unless current?
              unless review[:passed] == true && review[:verdict] == 'approve'
                return result(success: false, verdict: review[:verdict], reason: :review_not_approved)
              end
            end
            result(success: true, verdict: 'approve')
          end

          def result(success:, verdict:, reason: nil, **)
            { success: success, verdict: verdict, reason: reason,
              files_sha256: @snapshot.files_sha256, project_sha256: @snapshot.project_sha256,
              spec_sha256: @snapshot.spec_sha256, input_pins: @snapshot.input_pins,
              reviews: @reviews, verification: @verification }.compact
          end

          def rejected(reason:, error: nil, **)
            { success: false, verdict: 'reject', reason: reason, error: error }.compact
          end

          def immutable(value:, **)
            case value
            when Hash then value.transform_values { |item| immutable(value: item) }.freeze
            when Array then value.map { |item| immutable(value: item) }.freeze
            when String then value.dup.freeze
            else value.freeze
            end
          end
        end
      end
    end
  end
end
