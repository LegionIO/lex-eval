# frozen_string_literal: true

require 'digest/sha2'
require 'legion/json/helper'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Only the actual local Exec result for this immutable project is used.
        class ProjectSpecRunner
          include Legion::JSON::Helper

          def initialize(snapshot:, directory:, target:, verification:, **)
            @snapshot = snapshot
            @directory = directory
            @target = target
            @verification = verification
          end

          def run(code:, **)
            return failure(reason: 'reviewed source differs from tested snapshot') unless code == @snapshot.sources.fetch(@target)
            return failure(reason: 'project changed during verification') unless @snapshot.current? && @snapshot.staged_current?(directory: @directory)

            suite = @verification[:rspec]
            lint = @verification[:rubocop]
            unless @verification[:success] == true && verified_suite?(suite: suite) && verified_lint?(lint: lint)
              return failure(reason: 'native project verification did not pass')
            end

            counts = suite.fetch(:parsed)
            evidence = {
              code_sha256: @snapshot.files_sha256.fetch(File.join(@snapshot.path, @target)),
              project_sha256: @snapshot.project_sha256, spec_sha256: @snapshot.spec_sha256,
              verifier: 'Legion::Extensions::Exec::Runners::Bundler#verify_project', rspec: suite, rubocop: lint
            }
            evidence[:evidence_sha256] = Digest::SHA256.hexdigest(json_dump(evidence))
            { passed: true, exit_code: suite[:exit_code], errors: '',
              output: "#{counts[:examples]} examples, #{counts[:failures]} failures, #{counts[:pending]} pending", evidence: evidence }
          end

          private

          def completed?(result:)
            result.is_a?(Hash) && result[:success] == true && result[:exit_code].is_a?(Integer) && result[:exit_code].zero? && result[:parsed].is_a?(Hash) &&
              !result[:error] && !result[:timeout] && !result[:truncated]
          end

          def verified_suite?(suite:)
            return false unless completed?(result: suite)

            counts = suite[:parsed]
            examples, failures, pending, errors = counts.values_at(:examples, :failures, :pending, :errors_outside_of_examples)
            examples.is_a?(Integer) && examples.positive? && failures.is_a?(Integer) && failures.zero? && pending.is_a?(Integer) &&
              pending.between?(0, examples - 1) && errors.is_a?(Integer) && errors.zero? && counts[:passed] == true
          end

          def verified_lint?(lint:)
            return false unless completed?(result: lint)

            counts = lint[:parsed]
            counts[:files].is_a?(Integer) && counts[:files].positive? && counts[:offenses].is_a?(Integer) && counts[:offenses].zero? && counts[:clean] == true
          end

          def failure(reason:)
            { passed: false, exit_code: -1, output: '', errors: reason }
          end
        end
      end
    end
  end
end
