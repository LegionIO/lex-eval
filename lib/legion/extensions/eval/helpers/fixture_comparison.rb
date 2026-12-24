# frozen_string_literal: true

require 'legion/extensions/eval/helpers/fixture_source'

module Legion
  module Extensions
    module Eval
      module Helpers
        # The same static checks run independently for each snapshot. A
        # positive control must correct both original defects before a proposal
        # can receive a verdict. No author, branch or expected score is an input.
        class FixtureComparison
          def compare(before:, candidate:, reference:, **)
            original = analyze(sources: before)
            baseline = measure(files: original, original: original)
            proposed = measure(files: analyze(sources: candidate), original: original)
            reviewed = measure(files: analyze(sources: reference), original: original)
            reason = control_error(baseline: baseline, reviewed: reviewed)
            proposed = proposed.merge(passed: false, status: :unassessed) if reason

            { success: proposed[:passed], status: proposed[:status], verified: reason.nil?, executed: false,
              method: 'static_fixture_checks', before: baseline, candidate: proposed, reference: reviewed,
              reason: reason || (:missing_candidate if proposed[:status] == :unassessed) }.compact
          end

          private

          def analyze(sources:)
            return unless sources.is_a?(Hash) && sources.any?
            return unless sources.all? do |path, source|
              path.is_a?(String) && path.valid_encoding? && path.match?(%r{\Aspec/(?:[\w-]+/)*[\w-]+_spec\.rb\z}) &&
              source.is_a?(String) && source.valid_encoding?
            end

            sources.transform_values { |text| Legion::Extensions::Eval::Helpers::FixtureSource.new(source: text) }
          end

          def control_error(baseline:, reviewed:)
            checks = baseline.fetch(:checks)
            return :invalid_baseline unless checks[:examples_preserved] && !checks[:inert_actors] && !checks[:isolated_settings]
            return :invalid_reference unless reviewed[:passed]

            nil
          end

          def measure(files:, original:)
            present = !files.nil? && !original.nil?
            scope = present && files.keys.sort == original.keys.sort
            syntax = scope && files.values.all?(&:syntax)
            checks = {
              scope: scope, syntax: syntax,
              examples_preserved: syntax && original.all? { |path, old| files.fetch(path).preserved?(original: old) },
              inert_actors: syntax && original.all? { |path, old| files.fetch(path).actors_inert?(original: old) },
              isolated_settings: syntax && original.all? { |path, old| files.fetch(path).settings_preserved?(original: old) }
            }
            status = checks.values.all? ? :passed : :failed
            status = :unassessed unless present
            { passed: status == :passed, status: status, checks: checks, source_digests: scope ? files.transform_values(&:digest) : {} }
          end
        end
      end
    end
  end
end
