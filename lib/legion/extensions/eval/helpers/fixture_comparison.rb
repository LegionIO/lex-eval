# frozen_string_literal: true

require 'digest/sha2'
require 'prism'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Static checks for the timer and settings regression. The reviewer
        # receives source bytes, never an executable, a workspace or an author.
        class FixtureComparison
          def compare(before:, candidate:, reference:, **)
            original = analyze(sources: before)
            return { success: false, reason: :invalid_baseline } unless original && regression?(files: original)

            controls = measure(files: original, original: original)
            proposed = measure(files: analyze(sources: candidate), original: original)
            reviewed = measure(files: analyze(sources: reference), original: original)
            verified = !controls[:passed] && reviewed[:passed]
            { success: true, verified: verified, method: 'static_fixture_checks', executed: false,
              before: controls, candidate: proposed, reference: reviewed }
          end

          private

          def analyze(sources:)
            return unless sources.is_a?(Hash) && sources.any?
            return unless sources.all? { |path, source| path.is_a?(String) && source.is_a?(String) && source.valid_encoding? }

            sources.to_h do |path, source|
              parsed = Prism.parse(source)
              calls = []
              parsed.value.breadth_first_search do |node|
                calls << node if node.is_a?(Prism::CallNode)
                false
              end
              ordered = calls.sort_by { |call| call.location.start_offset }
              body = parsed.value.statements
              [path, { syntax: parsed.success?, calls: ordered, examples: examples(body: body),
                       outer: outer_statements(body: body), digest: Digest::SHA256.hexdigest(source) }]
            end
          end

          def regression?(files:)
            files.values.all? { |file| file[:syntax] && file[:examples].any? } &&
              files.values.any? { |file| constructors(calls: file[:calls]).any? } &&
              files.values.any? { |file| settings_stubs(calls: file[:calls]).any? }
          end

          def measure(files:, original:)
            scope = files.is_a?(Hash) && files.keys.sort == original.keys.sort
            syntax = scope && files.values.all? { |file| file[:syntax] }
            examples = syntax && examples_preserved?(files: files, original: original)
            timers = syntax && inert_actors?(files: files, original: original)
            settings = syntax && original.all? do |path, baseline|
              settings_stubs(calls: baseline[:calls]).empty? || isolated_settings?(calls: files.fetch(path)[:calls])
            end
            checks = { scope: scope, syntax: syntax, examples_preserved: examples, inert_actors: timers, isolated_settings: settings }
            { passed: checks.values.all?, checks: checks, source_digests: scope ? files.transform_values { |file| file[:digest] } : {} }
          end

          def outer_statements(body:)
            return [] unless body.is_a?(Prism::StatementsNode)

            body.body.map do |node|
              next node.arguments&.slice if node.is_a?(Prism::CallNode) && node.name == :describe && node.receiver&.slice == 'RSpec'

              node.slice
            end
          end

          def examples_preserved?(files:, original:)
            original.all? do |path, baseline|
              file = files.fetch(path)
              next false unless (file[:outer] - baseline[:outer]).empty?
              next false unless (baseline[:outer].grep(/\Arequire\b/) - file[:outer]).empty?

              file[:examples] == baseline[:examples] && file[:calls].none? { |call| %i[skip pending xit xdescribe xcontext].include?(call.name) }
            end
          end

          def inert_actors?(files:, original:)
            original.all? do |path, baseline|
              actual = constructors(calls: files.fetch(path)[:calls])
              actual.size == constructors(calls: baseline[:calls]).size && actual.all? { |call| call.name == :allocate }
            end
          end

          # Compare the executable tokens of every existing example. Ignore
          # layout and the one permitted receiver construction change.
          def examples(body:)
            return [] unless body.is_a?(Prism::StatementsNode)

            body.body.grep(Prism::CallNode).flat_map do |call|
              next [] unless call.block.is_a?(Prism::BlockNode)

              case call.name
              when :it then [signature(example: call)]
              when :describe, :context
                next [] if call.arguments&.slice&.match?(/\b(?:skip|pending):/)

                examples(body: call.block.body)
              else []
              end
            end
          end

          def signature(example:)
            receivers = %w[described_class actor_class]
            Prism.lex(example.slice).value.each_with_object([]) do |(token, _), result|
              next if %i[COMMENT NEWLINE IGNORED_NEWLINE EOF].include?(token.type)

              value = token.value
              value = 'new' if value == 'allocate' && result.last&.last == '.' && receivers.include?(result[-2]&.last)
              result << [token.type, value]
            end
          end

          def constructors(calls:)
            receivers = %w[described_class actor_class]
            calls.select { |node| %i[new allocate].include?(node.name) && receivers.include?(node.receiver&.slice) }
          end

          def settings_stubs(calls:)
            calls.select do |call|
              receiver = call.receiver
              next unless call.name == :to && receiver.is_a?(Prism::CallNode) && receiver.name == :allow
              next unless receiver.arguments&.slice.to_s.delete_prefix('::') == 'Legion::Settings'

              call.arguments&.breadth_first_search do |method|
                method.is_a?(Prism::CallNode) && method.name == :receive && method.arguments&.slice == ':dig'
              end
            end
          end

          def isolated_settings?(calls:)
            stubs = settings_stubs(calls: calls)
            return scoped_overlay?(calls: calls) if stubs.empty?

            defaults, strict = stubs.partition do |stub|
              matcher = stub.arguments.arguments.first
              matcher.is_a?(Prism::CallNode) && matcher.name == :and_call_original &&
                matcher.receiver.is_a?(Prism::CallNode) && matcher.receiver.name == :receive
            end
            return false if strict.empty?

            strict.all? do |target|
              defaults.any? { |fallback| applies?(calls: calls, fallback: fallback, target: target) }
            end
          end

          def scoped_overlay?(calls:)
            calls.any? do |call|
              next unless call.name == :with_overlay && call.receiver&.slice&.delete_prefix('::') == 'Legion::Settings'
              next unless call.block && call.arguments&.slice&.match?(/\bagents:\s*\{\s*directory:/)

              calls.any? { |item| item.name == :run && contains?(outer: call, inner: item) }
            end
          end

          def applies?(calls:, fallback:, target:)
            return false unless fallback.location.start_offset < target.location.start_offset
            return false unless calls.any? { |call| call.name == :before && contains?(outer: call, inner: fallback) }

            calls.none? do |group|
              %i[describe context].include?(group.name) && contains?(outer: group, inner: fallback) && !contains?(outer: group, inner: target)
            end
          end

          def contains?(outer:, inner:)
            outer.block && outer.location.start_offset < inner.location.start_offset && outer.location.end_offset > inner.location.end_offset
          end
        end
      end
    end
  end
end
