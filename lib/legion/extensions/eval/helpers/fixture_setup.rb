# frozen_string_literal: true

require 'prism'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Recognize narrowly scoped fixture operations from their syntax.
        # Unknown setup remains in the comparison, including any extra calls.
        module FixtureSetup
          def inert_timer?(step:, **)
            return false unless allowance?(step: step, receiver: 'Concurrent::TimerTask') && !step.block

            matcher = argument(call: step)
            return false unless matcher.is_a?(Prism::CallNode) && matcher.name == :and_return && !matcher.block
            return false unless matcher.receiver&.slice == 'receive(:new)'

            timer_double?(timer: argument(call: matcher))
          end

          def timer_double?(timer:, **)
            return false unless timer.is_a?(Prism::CallNode) && timer.name == :double && !timer.receiver && !timer.block

            methods = argument(call: timer)
            return false unless methods.is_a?(Prism::KeywordHashNode) && methods.elements.size == 2

            methods.elements.all? do |entry|
              entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode) && entry.value.is_a?(Prism::NilNode)
            end && methods.elements.map { |entry| entry.key.unescaped }.sort == %w[execute shutdown]
          end

          def delegated_directory(capture:, step:, **)
            return unless capture.is_a?(Prism::LocalVariableWriteNode) && capture.value.slice == 'Legion::Settings.method(:dig)'
            return unless allowance?(step: step, receiver: 'Legion::Settings') && argument(call: step)&.slice == 'receive(:dig)'
            return unless step.block.is_a?(Prism::BlockNode) && step.block.body.is_a?(Prism::StatementsNode) && step.block.body.body.one?

            name = step.block.parameters&.slice.to_s[/\A\|\*([a-z_]\w*)\|\z/, 1]
            return if !name || name == capture.name.to_s

            directory_branch(node: step.block.body.body.first, parameter: name, original: capture.name)
          end

          def directory_branch(node:, parameter:, original:, **)
            return unless node.is_a?(Prism::IfNode) && node.subsequent.is_a?(Prism::ElseNode)
            return unless node.predicate.slice.gsub(/\s+/, '') == "#{parameter}==[:agents,:directory]"

            fallback = node.subsequent.statements&.body
            return unless fallback&.one? && fallback.first.slice == "#{original}.call(*#{parameter})"

            override = node.statements&.body
            return unless override&.one?

            case override.first
            when statement(text: 'agents_dir') then :agents_dir
            when Prism::NilNode then :default_directory
            end
          end

          def statement(text:, **)
            Prism.parse(text).value.statements.body.first
          end

          def allowance?(step:, receiver:, **)
            return false unless step.is_a?(Prism::CallNode) && step.name == :to

            setup = step.receiver
            setup.is_a?(Prism::CallNode) && setup.name == :allow && !setup.block && !setup.receiver &&
              argument(call: setup)&.slice == receiver
          end

          def argument(call:, **)
            args = call.arguments&.arguments
            args.first if args&.one?
          end
        end
      end
    end
  end
end
