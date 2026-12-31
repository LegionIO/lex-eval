# frozen_string_literal: true

require 'digest/sha2'
require 'prism'
require 'legion/extensions/eval/helpers/fixture_setup'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Inspect a spec as data. Keep the enclosing RSpec groups, setup,
        # helpers and complete examples in order. Only fixture isolation may
        # change. Nothing here requires or evaluates the inspected source.
        class FixtureSource
          include Legion::Extensions::Eval::Helpers::FixtureSetup

          attr_reader :digest, :syntax, :examples, :constructors, :bindings

          def initialize(source:, **)
            @digest = Digest::SHA256.hexdigest(source)
            @layout = []
            @optional = []
            @examples = 0
            @constructors = []
            @unguarded = []
            @timer_scopes = []
            @bindings = []
            @settings_reads = Hash.new { |reads, scope| reads[scope] = [] }
            @default_directories = []
            @empty_loads = []
            @resets = []
            @isolated = true
            program = Prism.parse(source)
            @syntax = program.success?
            return unless syntax

            normalized = normalize_constructors(program: program.value, source: source)
            inspect_body(body: normalized.statements, scope: [])
          end

          def preserved?(original:, **)
            return false unless examples.positive? && examples == original.examples && @layout.size == original.layout.size
            return false unless @resets.size == original.resets.size && @optional.size <= original.optional.size
            return false unless @optional.all? { |statement| original.optional.grep(statement).any? }

            @layout.zip(original.layout).all? do |(type, node), (expected, prior)|
              type == expected && (node in ^prior)
            end
          end

          def settings_failure(original:, **)
            return :unsupported unless @isolated && !ambiguous? && bindings == original.bindings
            return :unsupported unless @resets.all? { |group| bindings.all? { |scope, _| scope.take(group.size) == group } }

            ambient = bindings.filter_map { |scope, directory| scope if directory.nil? } - @default_directories
            return if ambient.empty?

            ambient.one? && @empty_loads.include?(ambient.first) ? :missing_agents_default_present : :unsupported
          end

          # A broad default may precede the scoped read. Do not guess which
          # binding wins when a later stub replaces or wraps that read.
          def ambiguous?(**)
            @settings_reads.any? do |group, reads|
              bindings.none? { |scope, _| scope.take(group.size) == group } ||
                reads.drop_while { |read| read == :fallback }.size > 1
            end
          end

          def actors_inert?(original:, **)
            constructors.size == original.constructors.size && @unguarded.empty?
          end

          protected

          attr_reader :layout, :resets, :optional

          private

          # Change only the parsed method identifier before comparing trees.
          # Text inside a string, assertion or comment cannot substitute for
          # an actor construction at its original site.
          def normalize_constructors(program:, source:)
            targets = []
            names = %w[described_class actor_class]
            program.breadth_first_search do |node|
              if node.is_a?(Prism::CallNode) && %i[new allocate].include?(node.name) && names.include?(node.receiver&.slice)
                targets << node
                @constructors << node.name
                @unguarded << node.location.start_offset if node.name == :new
              end
              false
            end
            return program if targets.empty?

            copy = source.dup
            targets.sort_by { |node| node.message_loc.start_offset }.reverse_each do |node|
              next unless node.name == :allocate

              copy.bytesplice(node.message_loc.start_offset, node.message_loc.length, 'new'.ljust(node.message_loc.length))
            end
            Prism.parse(copy).value
          end

          def inspect_body(body:, scope:)
            body.body.each do |node|
              if scope.empty? && node.is_a?(Prism::UnlessNode) && node.predicate.is_a?(Prism::DefinedNode)
                @optional << node
              elsif group?(node: node)
                @layout << [:group, node.copy(block: nil)]
                inspect_body(body: node.block.body, scope: scope + [@layout.size])
                @layout << [:end, nil]
              elsif scope.any? && setup_hook?(node: node)
                inspect_setup(nodes: node.block.body.body, scope: scope)
              elsif scope.any? && hook?(node: node, name: :around) && isolated_hook?(hook: node, scope: scope)
                next
              else
                inspect_example(node: node, scope: scope) if node.is_a?(Prism::CallNode) && node.name == :it && node.block
                @layout << [:statement, node]
              end
            end
          end

          def inspect_example(node:, scope:)
            assertion = node.block.breadth_first_search do |call|
              call.is_a?(Prism::CallNode) && %i[to not_to to_not].include?(call.name) &&
                call.receiver.is_a?(Prism::CallNode) && call.receiver.name == :expect
            end
            @examples += 1 if assertion
            @empty_loads << scope if node.block.is_a?(Prism::BlockNode) && node.block.body&.slice == 'expect(Legion::Extensions.load_yaml_agents).to eq([])'
            return unless @timer_scopes.any? { |group| scope.take(group.size) == group }

            @unguarded.delete_if { |position| (node.location.start_offset...node.location.end_offset).cover?(position) }
          end

          def group?(node:)
            node.is_a?(Prism::CallNode) && %i[describe context].include?(node.name) &&
              node.block.is_a?(Prism::BlockNode) && node.block.parameters.nil? && node.block.body.is_a?(Prism::StatementsNode)
          end

          def hook?(node:, name:)
            node.is_a?(Prism::CallNode) && node.name == name && node.receiver.nil? && node.arguments.nil? && node.block.is_a?(Prism::BlockNode)
          end

          def setup_hook?(node:)
            hook?(node: node, name: :before) && node.block.parameters.nil? && node.block.body.is_a?(Prism::StatementsNode)
          end

          def inspect_setup(nodes:, scope:)
            if nodes.size == 2 && nodes.first.slice == 'Legion::Extensions.instance_variable_set(:@load_yaml_agents, nil)' &&
               nodes.last.is_a?(Prism::UnlessNode) && nodes.last.predicate.is_a?(Prism::DefinedNode)
              @resets << scope
              @optional << nodes.last
              return
            end

            consumed = nil
            nodes.each_with_index do |step, index|
              next if index == consumed

              directory = delegated_directory(capture: step, step: nodes[index + 1])
              if directory
                @settings_reads[scope] << :directory
                @bindings |= [[scope, (directory unless directory == :default_directory)]]
                consumed = index + 1
              elsif inert_timer?(step: step)
                @timer_scopes << scope
              else
                setting_or_statement(step: step, scope: scope)
              end
            end
          end

          def setting_or_statement(step:, scope:)
            case step
            when statement(text: 'allow(Legion::Settings).to receive(:dig).and_call_original')
              @settings_reads[scope] << :fallback
            when statement(text: 'allow(Legion::Settings).to receive(:dig).with(:agents, :directory).and_return(agents_dir)')
              strict_binding(scope: scope, value: :agents_dir)
            when statement(text: 'allow(Legion::Settings).to receive(:dig).with(:agents, :directory).and_return(nil)')
              strict_binding(scope: scope, value: nil)
            when statement(text: 'allow(Legion::Extensions).to receive(:default_agents_directory).and_return(nil)')
              # A nil :agents setting alone still reads the real default directory.
              @default_directories << scope
              @bindings |= [[scope, nil]]
            when statement(text: 'allow(Legion::Extensions).to receive(:default_agents_directory).and_return(agents_dir)')
              @bindings << [scope, :agents_dir]
            else
              @layout << [:before, step]
            end
          end

          def strict_binding(scope:, value:)
            @bindings |= [[scope, value]]
            @isolated &&= @settings_reads.any? { |group, reads| reads.include?(:fallback) && scope.take(group.size) == group }
            @settings_reads[scope] << :directory
          end

          def isolated_hook?(hook:, scope:)
            parameter = hook.block.parameters&.slice
            return false unless parameter&.match?(/\A\|[a-z_]\w*\|\z/)

            variable = parameter[1...-1]
            body = hook.block.body
            if restores_loader?(body: body, variable: variable)
              @resets << scope
            elsif overlay?(body: body, variable: variable)
              @bindings << [scope, :agents_dir]
            else
              return false
            end
            true
          end

          def overlay?(body:, variable:)
            return false unless body.is_a?(Prism::StatementsNode) && body.body.one?

            call = body.body.first
            return false unless call.is_a?(Prism::CallNode) && call.block.is_a?(Prism::BlockNode) && !call.block.parameters

            overlay = statement(text: 'Legion::Settings.with_overlay(agents: { directory: agents_dir })')
            return false unless call.copy(block: nil) in ^overlay

            actions = call.block.body
            actions.is_a?(Prism::StatementsNode) && actions.body.one? && actions.body.first.slice == "#{variable}.run"
          end

          def restores_loader?(body:, variable:)
            return false unless body.is_a?(Prism::BeginNode) && body.ensure_clause
            return false unless [body.rescue_clause, body.else_clause].all?(&:nil?)

            setup = body.statements&.body
            final = body.ensure_clause.statements&.body
            return false unless setup&.size == 3 && final&.one?

            prior, reset, run = setup
            return false unless prior.is_a?(Prism::LocalVariableWriteNode) && prior.name.to_s != variable

            [prior.value.slice, reset.slice, run.slice, final.first.slice] ==
              ['Legion::Extensions.instance_variable_get(:@load_yaml_agents)',
               'Legion::Extensions.instance_variable_set(:@load_yaml_agents, nil)', "#{variable}.run",
               "Legion::Extensions.instance_variable_set(:@load_yaml_agents, #{prior.name})"]
          end
        end
      end
    end
  end
end
