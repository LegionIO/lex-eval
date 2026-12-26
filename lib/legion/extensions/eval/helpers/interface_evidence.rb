# frozen_string_literal: true

require 'digest/sha2'
require 'legion/json/helper'
require 'prism'
require 'legion/extensions/eval/helpers/source_comparison'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Only the local reviewer can supply a table of prior measurements.
        # Operations are checked by reflection, never invoked.
        class InterfaceEvidence
          include Legion::JSON::Helper

          attr_reader :id

          # Only the operator's measured public members are eligible. The list
          # carries neither counts nor an indication of the expected result.
          def member_choices(**)
            return unless id && owner_name?(@owner.name) && current_methods?

            { owner: @owner.name, names: @methods.keys.map(&:name).sort.freeze }.freeze
          end

          # This checks declaration membership only. The host must also match
          # the complete selection to its approved measurements.
          def self.declared_choices?(declarations:, choices:, **)
            return false unless choices.is_a?(Hash) && declaration_text?(declarations)
            return false unless choices in { owner: String => owner, names: Array => names, **nil }
            return false unless owner_name?(owner)
            return false unless names.any? && names.all? { |name| member_name?(name) } && names == names.uniq.sort

            program = Prism.parse(declarations)
            return false unless program.success?

            methods = declarations_for(program: program.value, owner: owner)
            !methods.nil? && (names - methods.keys.map(&:name)).empty?
          end

          def initialize(caller_sha256:, declarations:, probe_sha256:, readings:, **)
            return unless checksum?(caller_sha256) && checksum?(probe_sha256)
            return unless declaration_text?(declarations)
            return unless readings.is_a?(Hash) && readings.any?

            @source = caller_sha256.dup.freeze
            @inventory = Digest::SHA256.hexdigest(declarations)
            @rows = verified_rows(readings: readings, declarations: declarations)
            return unless @rows

            signatures = @rows.keys.map { |name| [name, @methods.fetch(name).parameters] }
            @id = Digest::SHA256.hexdigest(json_dump([@source, @inventory, probe_sha256, @owner.name, signatures, @rows])).freeze
            freeze
          end

          def verified_member(method:, path:, original:, site:, **)
            return unless id && method.owner == @owner && @methods[method.name] == method
            return unless original[:digests][path] == @source && original[:digests].except(path).values == [@inventory]
            return unless site && site[:direct] && @methods.key?(site[:member])
            return unless @owner.public_method_defined?(site[:member])

            member = @owner.public_instance_method(site[:member])
            member if member == @methods[site[:member]]
          end

          # A measured result needs one distinguishable target and a current
          # table. Other operations can share a failure without sharing credit.
          def distinguishes?(method:, **)
            return false unless id && method.is_a?(UnboundMethod) && @methods[method.name] == method
            return false unless current_methods?

            @rows.values.one?(@rows.fetch(method.name))
          end

          def matching_member(expected:, **)
            return unless id

            name = @rows.key(verified_counts(expected))
            member = @methods[name]
            member if distinguishes?(method: member)
          end

          def discrepancy(expected:, attempted:, **)
            return if expected == attempted

            before = @rows.fetch(expected.name)
            after = @rows.fetch(attempted.name)
            metric = before.keys.find { |name| before[name] != after[name] }
            return unless metric

            { source: 'trusted_host_control', measured: true, criterion: 'public_interface', control: metric,
              attempted_operation: attempted.name.to_s, expected_count: before[metric], observed_count: after[metric] }
          end

          # Report only the chosen operation, without naming the target or any alternative.
          def measures(expected:, attempted_operation:, **)
            return unless distinguishes?(method: expected) && member_name?(attempted_operation)

            observed = @rows[attempted_operation.to_sym]
            return unless observed

            retain, changes = @rows.fetch(expected.name).partition { |metric, target| observed.fetch(metric) == target }
            repair = changes.to_h { |metric, target| [metric, { expected: target, observed: observed.fetch(metric) }] }
            { evidence_id: id, attempted_operation: attempted_operation, retain: retain.to_h, repair: repair }
          end

          class << self
            def valid_measures?(measures:, failures:, **)
              row = measure_row(measures)
              return false unless row && failures.is_a?(Array)

              failures.map(&:to_s) == (row[:repair].empty? ? [] : ['public_interface'])
            end

            # Compare the same expectations only. These labels never decide the grade.
            def measure_changes(before:, after:, **)
              first = measure_row(before)
              last = measure_row(after)
              return unless first && last && first[:id] == last[:id] && first[:targets] == last[:targets]
              return if first[:operation] == last[:operation] && first[:repair] != last[:repair]
              return if first[:operation] != last[:operation] && first[:repair].empty? && last[:repair].empty?

              { retained:   (first[:retain] & last[:retain]).sort,
                resolved:   (first[:repair].keys & last[:retain]).sort,
                regressed:  (first[:retain] & last[:repair].keys).sort,
                unresolved: (first[:repair].keys & last[:repair].keys).sort }
            end

            private

            def measure_row(value)
              fields = named_fields(value)
              return unless fields&.size == 4 && checksum?(fields['evidence_id']) && member_name?(fields['attempted_operation'])

              retain = named_fields(fields['retain'])
              repair = repair_counts(fields['repair'])
              return unless retain && repair && retain.values.all? { |n| count?(value: n) }

              targets = retain.merge(repair.transform_values { |pair| pair['expected'] })
              return if targets.empty? || targets.key?(fields['attempted_operation']) || targets.size != retain.size + repair.size

              { id: fields['evidence_id'], operation: fields['attempted_operation'], targets: targets, retain: retain.keys, repair: repair }
            end

            def repair_counts(fields)
              named_fields(fields)&.transform_values do |counts|
                pair = named_fields(counts)
                break unless pair&.size == 2 && count?(value: pair['expected']) && count?(value: pair['observed']) && pair['expected'] != pair['observed']

                pair
              end
            end
          end

          # Validate the same closed fields both when measuring and restoring.
          def self.valid?(observation:, failures:, **)
            return false unless failures.is_a?(Array)

            labels = failures.map(&:to_s)
            case observation
            in { source: 'trusted_host_control', measured: true, criterion: 'public_interface', control: String => metric,
                 attempted_operation: String => member, expected_count: Integer => expected, observed_count: Integer => actual, **nil }
              labels == ['public_interface'] && metric?(name: metric) && member_name?(member) &&
                count?(value: expected) && count?(value: actual) && expected != actual
            in { source: 'declaration', criterion: 'public_interface', control: 'unsupported_arguments', observed_input: Hash => counts, **nil }
              labels == %w[call_preserved public_interface] && parameter_mismatch?(counts: counts)
            in { source: 'syntax_tree', criterion: 'call_preserved', control: 'changed_literal', argument_kind: 'positional' | 'keyword',
                 argument_position: Integer => index, **nil }
              labels == ['call_preserved'] && count?(value: index) && index.positive?
            else
              false
            end
          end

          def self.metric?(name:, **)
            name.is_a?(String) && name.ascii_only? && name.match?(/\A[a-z][a-z0-9_]{0,63}\z/)
          end

          # The wire representation uses unsigned 32-bit counts.
          def self.count?(value:, **)
            value.is_a?(Integer) && value.between?(0, 0xffff_ffff)
          end

          def self.parameter_mismatch?(counts:, **)
            return false unless counts in { minimum: Integer => lower, maximum: Integer | nil, supplied: Integer,
                                            missing_keywords: Integer, extra_keywords: Integer, **nil }
            return false unless counts.values.compact.all? { |value| count?(value: value) }

            upper = counts[:maximum]
            return false if upper && upper < lower

            Legion::Extensions::Eval::Helpers::SourceComparison.argument_mismatch?(counts: counts)
          end

          private

          def verified_rows(readings:, declarations:)
            program = Prism.parse(declarations)
            return unless program.success? && readings.keys.all?(UnboundMethod)

            @owner = readings.keys.first.owner
            return unless named_owner?

            @methods = readings.keys.to_h { |member| [member.name, member] }.freeze
            return unless @methods.size == readings.size

            signatures = declarations_for(program: program.value, owner: @owner.name)
            return unless signatures && readings.keys.all? { |member| declared?(member: member, signatures: signatures) }

            rows = readings.sort_by { |member, _| member.name.to_s }.to_h { |member, data| [member.name, verified_counts(data)] }
            return if rows.value?(nil) || rows.values.map(&:keys).uniq.size != 1

            rows.freeze
          end

          def named_owner?
            @owner.is_a?(Class) && @owner.name && @owner.instance_method(:method_missing).owner == BasicObject
          end

          # The live table and the proposed list share the same declaration
          # grammar. Neither resolves a class named by the submitted source.
          module Declarations
            private

            def checksum?(value)
              value.is_a?(String) && value.ascii_only? && value.match?(/\A[a-f0-9]{64}\z/)
            end

            # Probes use String metric names. Legion::JSON restores Symbols.
            # Reject spelling collisions before checking counts.
            def named_fields(fields)
              return unless fields.is_a?(Hash) && fields.keys.all? { |key| key.is_a?(String) || key.is_a?(Symbol) }

              named = fields.transform_keys(&:to_s)
              named if named.size == fields.size && named.keys.all? { |key| Legion::Extensions::Eval::Helpers::InterfaceEvidence.metric?(name: key) }
            end

            def declaration_text?(text)
              text.is_a?(String) && text.valid_encoding? && (text.ascii_only? || text.encoding == Encoding::UTF_8) && !text.include?("\0")
            end

            def owner_name?(name)
              name.is_a?(String) && name.ascii_only? && name.match?(/\A[A-Z]\w*(?:::[A-Z]\w*)*\z/)
            end

            def member_name?(name)
              name.is_a?(String) && name.ascii_only? && name.match?(/\A[a-z_]\w*[?!]?\z/)
            end

            # Accept one named class in its declared namespace. Ignore literal
            # attr_reader declarations as witnesses and reject ambiguous scopes.
            def declarations_for(program:, owner:)
              parts = owner.split('::')
              statements = program.statements
              while parts.any?
                return unless statements.is_a?(Prism::StatementsNode) && statements.body.one?

                node = statements.body.first
                names = namespace(node: node, nested: statements != program.statements)
                return unless names && names == parts.shift(names.size)

                statements = node.body
              end
              direct_signatures(nodes: statements.body) if node.is_a?(Prism::ClassNode) && statements.is_a?(Prism::StatementsNode)
            end

            def namespace(node:, nested:)
              return unless node.is_a?(Prism::ModuleNode) || node.is_a?(Prism::ClassNode)
              return if node.is_a?(Prism::ClassNode) && node.superclass

              full = node.constant_path.slice
              return if nested && full.start_with?('::')

              names = full.delete_prefix('::').split('::')
              names if names.any?
            end

            def direct_signatures(nodes:)
              definitions = {}
              all_names = []
              nodes.each do |node|
                if node.is_a?(Prism::DefNode) && !node.receiver && !node.body
                  all_names << node.name
                  definitions[node.name] = node.parameters&.signature.to_a
                else
                  readers = reader_names(node: node)
                  return nil unless readers

                  all_names.concat(readers)
                end
              end
              definitions if all_names.uniq == all_names
            end

            def reader_names(node:)
              return unless node.is_a?(Prism::CallNode) && node.name == :attr_reader && !node.receiver && !node.block

              symbols = node.arguments&.arguments
              symbols.map { |symbol| symbol.unescaped.to_sym } if symbols&.any? && symbols.all?(Prism::SymbolNode)
            end
          end
          private_constant :Declarations
          include Declarations
          extend Declarations

          def current_methods?
            @methods.all? { |name, entry| @owner.public_method_defined?(name) && @owner.public_instance_method(name) == entry }
          end

          def declared?(member:, signatures:)
            return false unless member.owner == @owner && @owner.public_method_defined?(member.name)
            return false unless member.source_location && @owner.public_instance_method(member.name) == member
            return false unless member_name?(member.name.to_s)

            signatures[member.name] == member.parameters
          end

          def verified_counts(data)
            data = named_fields(data)
            return unless data&.any? && data.values.all? { |count| self.class.count?(value: count) }
            return if data.keys.any? { |name| @methods.keys.any? { |member| member.to_s == name } }

            data.sort.to_h.freeze
          end
        end
      end
    end
  end
end
