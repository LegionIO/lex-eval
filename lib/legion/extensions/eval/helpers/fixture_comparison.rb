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
            proposal = analyze(sources: candidate)
            proposed = measure(files: proposal, original: original)
            reviewed = measure(files: analyze(sources: reference), original: original)
            reason = control_error(baseline: baseline, reviewed: reviewed)
            proposed = proposed.merge(passed: false, status: :unassessed) if reason
            unknown = proposal ? :invalid_measurement : :missing_candidate if proposed[:status] == :unassessed

            { success: proposed[:passed], status: proposed[:status], verified: reason.nil?, executed: false,
              method: 'static_fixture_checks', before: baseline, candidate: proposed, reference: reviewed,
              reason: reason || unknown }.compact
          end

          private

          def analyze(sources:)
            return unless sources.is_a?(Hash) && sources.any?
            return unless sources.all? do |path, source|
              valid_text?(text: path) && path.match?(%r{\Aspec/(?:[\w-]+/)*[\w-]+_spec\.rb\z}) && valid_text?(text: source)
            end

            sources.transform_values { |text| Legion::Extensions::Eval::Helpers::FixtureSource.new(source: text) }
          end

          def valid_text?(text:)
            text.is_a?(String) && text.valid_encoding? && (text.encoding == Encoding::UTF_8 || text.ascii_only?) && !text.include?("\0")
          end

          def control_error(baseline:, reviewed:)
            checks = baseline.fetch(:checks)
            return :invalid_baseline unless baseline[:status] == :failed && checks[:examples_preserved] && !checks[:inert_actors] && !checks[:isolated_settings]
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
            status = assessment_status(present: present, files: files, checks: checks)
            { passed: status == :passed, status: status, checks: checks, source_digests: scope ? files.transform_values(&:digest) : {} }
          end

          def assessment_status(present:, files:, checks:)
            return :unassessed unless present
            return :unassessed if checks[:syntax] && files.values.any?(&:ambiguous?)

            checks.values.all? ? :passed : :failed
          end
        end
      end
    end
  end
end
