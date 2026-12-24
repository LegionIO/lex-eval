# frozen_string_literal: true

require 'legion/extensions/eval/helpers/public_interface_comparison'

module Legion
  module Extensions
    module Eval
      module Helpers
        # A supported operation can still give the wrong result. This separate
        # opt-in comparison uses only approved counts on the unchanged call.
        class MeasuredInterfaceComparison < Legion::Extensions::Eval::Helpers::PublicInterfaceComparison
          METHOD = Legion::Extensions::Eval::Helpers::SourceComparison::MEASURED

          def initialize(measurement_id: nil, retain_checks: false, **)
            super(**)
            @approved = measurement_id.dup.freeze if measurement_id.is_a?(String)
            @retain_checks = retain_checks == true
          end

          def compare(**)
            report = super
            return report unless report[:verified]

            report[:measurement_id] = @approved
            return report unless @retain_checks

            # A pass already proves the exact member. Only a measured discrepancy
            # identifies a different verified member on the unchanged call.
            attempt = report[:success] ? @method.name.to_s : report.dig(:counterexample, :observation, :attempted_operation)
            return report unless attempt

            counts = @measurements.measures(expected: @method, attempted_operation: attempt)
            counts ? report.merge(measures: counts) : report
          end

          # A trusted control changes exactly one operation in the original
          # source. Check the complete file against the operator's independent
          # fingerprint and reuse the same negative and positive controls.
          def approved_reference(before:, reference_sha256:, members:, **)
            original = analyze(sources: before)
            return unless original&.dig(:site, :direct) && trusted?

            shape = arguments(site: original[:site])
            return unless shape && members.all? { |member| accepted?(shape: shape, member: member) }

            location = original[:site][:message_loc]
            caller = before.fetch(@path)
            changed = caller.byteslice(0...location.start_offset) + @method.name.to_s + caller.byteslice(location.end_offset..)
            return unless Digest::SHA256.hexdigest(changed) == reference_sha256

            reference = before.merge(@path => changed.freeze).freeze
            baseline = measure(files: original, original: original)
            reviewed = measure(files: analyze(sources: reference), original: original)
            reference unless control_error(baseline: baseline, reviewed: reviewed)
          end

          private

          def measure(files:, original:)
            row = super
            return row unless trusted? && row[:checks][:call_preserved]

            site = files[:site]
            member = @measurements&.verified_member(method: @method, path: @path, original: original, site: site)
            shape = arguments(site: site) if member
            return row.merge(passed: false, status: :unassessed) unless shape && accepted?(shape: shape, member: member)

            row
          end

          def control_error(baseline:, reviewed:, **)
            return :invalid_measurement unless trusted? && @approved && @measurements&.id == @approved && @measurements.distinguishes?(method: @method)
            return :invalid_baseline unless baseline[:status] == :failed && baseline[:checks][:call_preserved]
            return :invalid_reference unless reviewed[:passed]

            nil
          end
        end
      end
    end
  end
end
