# frozen_string_literal: true

require 'legion/extensions/eval/helpers/fixture_source'
require 'legion/extensions/eval/helpers/source_comparison'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Either original isolation failure suffices. All checks apply to
        # both the independent control and the proposed change.
        class FixtureComparison
          include Legion::Extensions::Eval::Helpers::SourceComparison

          METHOD = Legion::Extensions::Eval::Helpers::SourceComparison::FIXTURE

          def initialize(measurements: nil, **)
            @measurements = measurements
          end

          private

          # Only a trusted local operator supplies these independent host
          # readings. They can explain an existing failure, never assign a grade.
          def counterexample(files:, original:, checks:)
            return unless @measurements.is_a?(Array) && @measurements.size == 2 && @measurements.all?(Hash)
            return unless checks.except(:isolated_settings).values.all?

            failures = files.filter_map { |path, source| source.settings_failure(original: original.fetch(path)) }
            return unless failures == [:missing_agents_default_present]

            empty, populated = @measurements
            version = empty[:host_version]
            return unless version.is_a?(String) && version.ascii_only? && version.match?(/\A\d+\.\d+\.\d+\z/)
            return unless @measurements.each_with_index.all? do |row, count|
              row.eql?({ host_version: version, configured_directory: nil, default_definition_count: count, observed_count: count })
            end

            { criterion: 'isolated_settings', control: failures.first.to_s, baseline_count: empty[:observed_count],
              observed_input: populated.slice(:configured_directory, :default_definition_count),
              expected_count: empty[:observed_count], observed_count: populated[:observed_count], measured: true,
              source: 'trusted_host_control', evidence_id: "legionio:#{version}:#{failures.first}:v1" }
          end

          def analyze(sources:)
            return unless sources.is_a?(Hash) && sources.any?
            return unless sources.all? do |path, source|
              valid_text?(text: path) && path.match?(%r{\Aspec/(?:[\w-]+/)*[\w-]+_spec\.rb\z}) && valid_text?(text: source)
            end

            sources.transform_values { |text| Legion::Extensions::Eval::Helpers::FixtureSource.new(source: text) }
          end

          def control_error(baseline:, reviewed:, **)
            checks = baseline.fetch(:checks)
            return :invalid_baseline unless baseline[:status] == :failed && checks[:examples_preserved]
            return :invalid_baseline if checks[:inert_actors] && checks[:isolated_settings]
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
              isolated_settings: syntax && original.all? { |path, old| files.fetch(path).settings_failure(original: old).nil? }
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
