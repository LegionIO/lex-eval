# frozen_string_literal: true

require 'legion/logging/helper'
require 'legion/extensions/eval/helpers/measured_interface_comparison'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Resolve a preapproved local observation table without evaluating
        # caller text, loading a class or invoking a proposed operation.
        class MeasurementControl
          attr_reader :public_interface, :fixture_measurements, :reference

          class << self
            include Legion::Logging::Helper

            def resolve(document:, case_id:, sources:, location:, choices:, measurement_id:, **)
              return unless valid_document?(document: document, case_id: case_id)
              return unless location in { path: String => path, line: Integer, **nil }
              return unless sources.is_a?(Hash) && sources.size == 2 && sources.key?(path) && sources.keys.all?(String) && sources.values.all?(String)

              before = sources.transform_values { |text| text.dup.freeze }.freeze
              declarations = before.except(path).values.first
              methods = approved_methods(declarations: declarations, choices: choices, implementation: document[:implementation_sha256])
              return unless methods

              evidence, member = controls(document: document, caller_sha256: Digest::SHA256.hexdigest(before.fetch(path)),
                                          declarations: declarations, methods: methods)
              return unless evidence && evidence.id == measurement_id && evidence.member_choices == choices

              api = { path: path.dup.freeze, line: location[:line], receiver: document[:receiver].to_sym, method: member }.freeze
              reviewer = Legion::Extensions::Eval::Helpers::MeasuredInterfaceComparison.new(public_interface: api, measurements: evidence,
                                                                                            measurement_id: measurement_id)
              reference = reviewer.approved_reference(before: before, reference_sha256: document[:reference_sha256], members: methods.values)
              new(public_interface: api, fixture_measurements: evidence, reference: reference) if reference
            rescue IOError, SystemCallError => e
              handle_exception(e, level: :warn, operation: :measurement_control)
              nil
            end

            private

            def valid_document?(document:, case_id:)
              return false unless case_id.is_a?(String) && case_id.ascii_only? && case_id.match?(/\A[a-f0-9]{64}\z/)
              return false unless document in { case_id: ^case_id, receiver: String => receiver, implementation_sha256: String,
                                                reference_sha256: String, primary: Hash, held_out: Hash, **nil }

              receiver.ascii_only? && receiver.match?(/\A[a-z_]\w*\z/)
            end

            # The class comes from the operator's approved declaration list.
            # Inspect directly defined, loaded constants only, never autoloads.
            def approved_methods(declarations:, choices:, implementation:)
              return unless Legion::Extensions::Eval::Helpers::InterfaceEvidence.declared_choices?(declarations: declarations, choices: choices)

              owner = choices[:owner].split('::').reduce(Object) do |scope, part|
                break unless scope.is_a?(Module) && scope.const_defined?(part, false) && !scope.autoload?(part, false)

                scope.const_get(part, false)
              end
              return unless owner.is_a?(Class) && owner.name == choices[:owner]
              return unless choices[:names].all? { |name| owner.public_method_defined?(name, false) }

              methods = choices[:names].to_h { |name| [name, owner.public_instance_method(name)] }
              methods if implementation_matches?(methods: methods, fingerprint: implementation)
            end

            def implementation_matches?(methods:, fingerprint:)
              paths = methods.values.map { |member| member.source_location&.first }.uniq
              return false unless paths in [String => path]

              File.file?(path) && Digest::SHA256.file(path).hexdigest == fingerprint
            end

            def controls(document:, caller_sha256:, declarations:, methods:)
              return if document[:primary][:probe_sha256] == document[:held_out][:probe_sha256]

              primary, held_out = document.values_at(:primary, :held_out).map do |profile|
                next unless profile in { probe_sha256: String, expected: Hash, readings: Hash => readings, **nil }
                next unless readings.keys.all? { |name| name.is_a?(Symbol) || name.is_a?(String) } && readings.keys.map(&:to_s).sort == methods.keys

                evidence = Legion::Extensions::Eval::Helpers::InterfaceEvidence.new(
                  caller_sha256: caller_sha256, declarations: declarations, probe_sha256: profile[:probe_sha256],
                  readings: readings.transform_keys { |name| methods.fetch(name.to_s) }
                )
                member = evidence.matching_member(expected: profile[:expected])
                [evidence, member] if member
              end

              primary if primary && held_out && primary.last.equal?(held_out.last)
            end
          end

          def initialize(public_interface:, fixture_measurements:, reference:, **)
            @public_interface = public_interface
            @fixture_measurements = fixture_measurements
            @reference = reference
            freeze
          end
          private_class_method :new

          def inspect
            "#<#{self.class.name}>"
          end
        end
      end
    end
  end
end
