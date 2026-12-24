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

          def initialize(measurement_id: nil, **)
            super(**)
            @approved = measurement_id.dup.freeze if measurement_id.is_a?(String)
          end

          def compare(**)
            report = super
            report[:verified] ? report.merge(measurement_id: @approved) : report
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
