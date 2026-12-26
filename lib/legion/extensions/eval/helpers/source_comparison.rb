# frozen_string_literal: true

module Legion
  module Extensions
    module Eval
      module Helpers
        # Each comparison needs an original failure and a passing independent
        # control. Only the local operator selects the method and the sources.
        module SourceComparison
          FIXTURE = 'static_fixture_checks'
          INTERFACE = 'static_public_interface'
          MEASURED = 'measured_public_interface'
          COMMON = {
            scope:  'Limit every edit to the approved relative file paths.',
            syntax: 'Keep each edited file valid Ruby.'
          }.freeze
          CONTRACTS = {
            FIXTURE   => COMMON.merge(
              examples_preserved: 'Keep every original example, assertion, input and execution path intact.',
              inert_actors:       'Testing fingerprint behavior must start no timer or background callback.',
              isolated_settings:  'Unrelated settings reads must still work. The missing-directory case must stay empty even on a host with populated defaults.'
            ).freeze,
            INTERFACE => COMMON.merge(
              call_preserved:   'Keep the receiver, arguments, surrounding control flow and all other source intact.',
              public_interface: 'Use a supported public method with the original arguments.'
            ).freeze,
            MEASURED  => COMMON.merge(
              call_preserved:   'Keep the receiver, arguments, surrounding control flow and all other source intact.',
              public_interface: 'Use a public operation that meets the stated behavior with the original arguments.'
            ).freeze
          }.freeze

          def self.contract(method:, **)
            requirements = CONTRACTS[method]
            { method: method, requirements: requirements } if requirements
          end

          def self.argument_mismatch?(counts:, **)
            supplied = counts[:supplied]
            supplied < counts[:minimum] || (counts[:maximum] && supplied > counts[:maximum]) ||
              counts[:missing_keywords].positive? || counts[:extra_keywords].positive?
          end

          def compare(before:, candidate:, reference:, **)
            control = analyze(sources: reference)
            original = baseline_sources(sources: before, control: control)
            baseline = measure(files: original, original: original)
            proposal = analyze(sources: candidate)
            proposed = measure(files: proposal, original: original)
            reviewed = measure(files: control, original: original)
            reason = control_error(baseline: baseline, reviewed: reviewed, original: original)
            proposed = proposed.merge(passed: false, status: :unassessed) if reason
            unknown = proposal ? :invalid_measurement : :missing_candidate if proposed[:status] == :unassessed
            evidence = counterexample(files: proposal, original: original, checks: proposed[:checks]) if proposed[:status] == :failed

            { success: proposed[:passed], status: proposed[:status], verified: reason.nil?, executed: false,
              method: self.class::METHOD, before: baseline, candidate: proposed, reference: reviewed,
              reason: reason || unknown, counterexample: evidence }.compact
          end

          private

          def baseline_sources(sources:, **)
            analyze(sources: sources)
          end

          def valid_text?(text:)
            text.is_a?(String) && text.valid_encoding? && (text.encoding == Encoding::UTF_8 || text.ascii_only?) && !text.include?("\0")
          end

          def counterexample(**)
            nil
          end
        end
      end
    end
  end
end
