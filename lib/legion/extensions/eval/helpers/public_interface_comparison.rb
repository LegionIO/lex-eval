# frozen_string_literal: true

require 'digest/sha2'
require 'prism'
require 'legion/extensions/eval/helpers/source_comparison'
require 'legion/extensions/eval/helpers/interface_evidence'

module Legion
  module Extensions
    module Eval
      module Helpers
        # The operator identifies the actual Ruby API and one call site.
        # Source text supplies neither a class to load nor a method to invoke.
        class PublicInterfaceComparison
          include Legion::Extensions::Eval::Helpers::SourceComparison

          METHOD = Legion::Extensions::Eval::Helpers::SourceComparison::INTERFACE

          def initialize(public_interface:, measurements: nil, **)
            return unless public_interface in { path: String, line: Integer, receiver: Symbol, method: UnboundMethod, **nil }

            @path = public_interface[:path].dup.freeze
            @line = public_interface[:line]
            @receiver = public_interface[:receiver]
            @method = public_interface[:method]
            @measurements = measurements if measurements.instance_of?(Legion::Extensions::Eval::Helpers::InterfaceEvidence)
          end

          # Evidence explains an already failed comparison. It never decides a grade.
          def counterexample(files:, original:, checks:, **)
            return unless @measurements && checks[:scope] && checks[:syntax]
            return unless files[:digests].except(@path) == original[:digests].except(@path)

            before = original[:site]
            site = files[:site]
            return unless before[:direct] && site && before[:receiver] == site[:receiver] && before[:surroundings] == site[:surroundings]

            member = @measurements.verified_member(method: @method, path: @path, original: original, site: site)
            return unless member

            detail = explain_call(before: before, site: site, member: member, checks: checks)
            failed = checks.reject { |_, passed| passed }.keys
            return unless Legion::Extensions::Eval::Helpers::InterfaceEvidence.valid?(observation: detail, failures: failed)

            { evidence_id: @measurements.id, observation: detail }
          end

          def trusted?
            return false unless @method && @line.positive? && valid_path?(path: @path)
            return false unless @receiver.to_s.ascii_only? && @receiver.to_s.match?(/\A[a-z_]\w*\z/)
            return false if @method.source_location.nil? && @method.arity.negative?

            owner = @method.owner
            owner.is_a?(Class) && owner.public_method_defined?(@method.name) &&
              owner.public_instance_method(@method.name) == @method && owner.instance_method(:method_missing).owner == BasicObject
          end

          def valid_path?(path:, **)
            valid_text?(text: path) && path.match?(%r{\A(?:[\w-]+/)*[\w-]+\.rb\z})
          end

          def analyze(sources:, **)
            return unless sources.is_a?(Hash) && sources.any?
            return unless sources.all? { |path, source| valid_path?(path: path) && valid_text?(text: source) }

            syntax = true
            site = nil
            digests = sources.to_h do |path, source|
              parsed = Prism.parse(source)
              syntax &&= parsed.success?
              site = call_site(program: parsed.value, source: source) if path == @path && parsed.success?
              [path, Digest::SHA256.hexdigest(source)]
            end
            { digests: digests, syntax: syntax, site: site }
          end

          # A direct call to the approved member may have one missing required
          # keyword. Only the independent reference selects its caller binding.
          def baseline_sources(sources:, control:, **)
            original = super
            site = original&.dig(:site)
            return original unless self.class::METHOD == Legion::Extensions::Eval::Helpers::SourceComparison::INTERFACE
            return original unless trusted? && site && site[:direct] && site[:member] == @method.name && site[:parameters]&.include?(@receiver)

            keyword = omitted_keyword(site: site)
            return original unless keyword

            original.merge(keyword: keyword, parameter: forwarded_parameter(site: control&.dig(:site), keyword: keyword))
          end

          def omitted_keyword(site:, **)
            shape = arguments(site: site)
            return unless shape && (shape[:positional] + shape[:keywords].values).all? { |node| simple_input?(node: node) }

            missing = required_keywords(params: @method.parameters) - shape[:keywords].keys
            missing.first if missing.one?
          end

          # Keyword order may vary only when the original arguments cannot
          # reassign the caller parameter before it is read.
          def simple_input?(node:, **)
            node = node.value if node.is_a?(Prism::ImplicitNode)
            node.is_a?(Prism::LocalVariableReadNode) || literal?(node: node)
          end

          def forwarded_parameter(site:, keyword:, **)
            return unless site && site[:parameters]

            value = arguments(site: site)&.dig(:keywords, keyword)
            value = value.value if value.is_a?(Prism::ImplicitNode)
            value.name if value.is_a?(Prism::LocalVariableReadNode) && value.depth.zero? && site[:parameters].include?(value.name)
          end

          def control_error(baseline:, reviewed:, original:, **)
            return :invalid_measurement unless trusted?
            return :invalid_baseline unless baseline[:status] == :failed && baseline[:checks][:call_preserved]

            owner = @method.owner
            name = original[:site][:member]
            return :invalid_baseline if !original[:keyword] && (owner.method_defined?(name) || owner.private_method_defined?(name))
            return :invalid_reference unless reviewed[:passed]

            nil
          end

          def measure(files:, original:, **)
            present = !files.nil? && !original.nil?
            scope = present && files[:digests].key?(@path) && files[:digests].keys.sort == original[:digests].keys.sort
            syntax = scope && files[:syntax]
            checks = {
              scope: scope, syntax: syntax,
              call_preserved: syntax && preserved?(files: files, original: original),
              public_interface: syntax && supported?(site: files[:site], original: original)
            }
            status = checks.values.all? ? :passed : :failed
            status = :unassessed unless present && trusted?
            status = :unassessed if original&.key?(:keyword) && !checks[:call_preserved]
            { status: status, passed: status == :passed, checks: checks, source_digests: files ? files[:digests] : {} }
          end

          def preserved?(files:, original:, **)
            return false unless files[:digests].except(@path) == original[:digests].except(@path)

            current = files[:site]
            previous = original[:site]
            return false unless current && previous && current[:surroundings] == previous[:surroundings] && current[:receiver] == previous[:receiver]
            return preserved_inputs?(previous: previous, current: current, keyword: original[:keyword]) if original[:keyword]

            same_input?(expected: previous[:arguments], actual: current[:arguments])
          end

          def preserved_inputs?(previous:, current:, keyword:, **)
            return false unless current[:direct] && current[:member] == previous[:member]

            old = arguments(site: previous)
            new_call = arguments(site: current)
            return false unless new_call && old[:keywords].keys == new_call[:keywords].keys - [keyword]

            expected = old[:positional] + old[:keywords].values
            actual = new_call[:positional] + new_call[:keywords].except(keyword).values
            expected.size == actual.size && expected.each_with_index.all? { |value, index| same_input?(expected: value, actual: actual[index]) }
          end

          # Prism compares floats numerically, so its structural match alone
          # accepts a changed sign on zero. Preserve literal and local tokens
          # while still accepting changes to whitespace around the arguments.
          def same_input?(expected:, actual:, **)
            return false unless actual in ^expected
            return true if expected.nil? || actual.slice == expected.slice

            input_tokens(node: expected) == input_tokens(node: actual)
          end

          def input_tokens(node:, **)
            tokens = []
            node.breadth_first_search do |part|
              tokens << part.slice if literal?(node: part) || part.is_a?(Prism::LocalVariableReadNode)
              false
            end
            tokens
          end

          # Inspect complete statements only. A method name in a string,
          # argument, comment or unrelated receiver cannot stand in for a call.
          def call_site(program:, source:, **)
            sites = []
            program.breadth_first_search do |node|
              if node.is_a?(Prism::StatementsNode)
                node.body.each do |statement|
                  next unless statement.location.start_line == @line && statement.location.end_line == @line

                  site = recognize(call: statement, source: source)
                  sites << site if site
                end
              end
              false
            end
            return unless sites.one?

            site = sites.first
            return site unless site[:direct] && site[:member] == @method.name

            chain = program.tunnel(@line, site[:message_loc].start_column)
            if chain in [*, Prism::DefNode => method, Prism::StatementsNode[body: [_]], Prism::CallNode]
              site[:parameters] = method.parameters&.signature.to_a.filter_map { |kind, name| name if %i[req keyreq].include?(kind) }
            end
            site
          end

          def recognize(call:, source:, **)
            return unless ordinary?(node: call)

            # A missing zero-argument accessor can precede the terminal
            # operation. Keep the terminal arguments when removing that hop.
            member = call
            unless receiver?(node: call.receiver)
              member = call.receiver
              return unless ordinary?(node: member) && !member.arguments && receiver?(node: member.receiver)
            end
            range = call.location
            {
              member:       member.name,
              message_loc:  member.message_loc,
              receiver:     member.receiver.type,
              direct:       member.equal?(call),
              arguments:    call.arguments,
              surroundings: [source.byteslice(0...range.start_offset), source.byteslice(range.end_offset..)]
            }
          end

          def ordinary?(node:, **)
            node.is_a?(Prism::CallNode) && node.call_operator == '.' && !node.block && node.message == node.name.to_s
          end

          def receiver?(node:, **)
            (node.is_a?(Prism::LocalVariableReadNode) || (node.is_a?(Prism::CallNode) && node.variable_call?)) && node.name == @receiver
          end

          def supported?(site:, original:, **)
            return false unless site && site[:direct] && site[:member] == @method.name

            shape = arguments(site: site)
            return false unless shape && accepted?(shape: shape, member: @method)
            return true unless original[:keyword]

            expected = original[:parameter]
            !expected.nil? && expected == forwarded_parameter(site: site, keyword: original[:keyword])
          end

          def arguments(site:, **)
            values = site[:arguments]&.arguments.to_a.dup
            keywords = values.pop if values.last.is_a?(Prism::KeywordHashNode)
            return if values.any? { |value| value.is_a?(Prism::SplatNode) || value.is_a?(Prism::ForwardingArgumentsNode) }

            entries = keywords&.elements.to_a
            return unless entries.all? { |entry| entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode) }

            names = entries.map { |entry| entry.key.unescaped }
            return unless names.uniq == names

            { positional: values, keywords: names.zip(entries.map(&:value)).to_h }
          end

          def required_keywords(params:, **)
            params.filter_map { |kind, key| key.to_s if kind == :keyreq }
          end

          def counts(shape:, member:, **)
            params = member.parameters
            names = shape[:keywords].keys
            minimum = params.count { |kind, _| kind == :req }
            maximum = minimum + params.count { |kind, _| kind == :opt } unless params.any? { |kind, _| kind == :rest }
            required = required_keywords(params: params)
            optional = params.filter_map { |kind, key| key.to_s if kind == :key }
            extra = params.any? { |kind, _| kind == :keyrest } ? 0 : (names - required - optional).size
            { minimum: minimum, maximum: maximum, supplied: shape[:positional].size,
              missing_keywords: (required - names).size, extra_keywords: extra }
          end

          def accepted?(shape:, member:, **)
            !Legion::Extensions::Eval::Helpers::SourceComparison.argument_mismatch?(counts: counts(shape: shape, member: member))
          end

          def explain_call(before:, site:, member:, checks:, **)
            shape = arguments(site: site)
            return unless shape

            if checks[:call_preserved]
              return unless accepted?(shape: shape, member: member)

              return @measurements.discrepancy(expected: @method, attempted: member)
            end
            return unless member == @method
            return changed_literal(original: arguments(site: before), proposal: shape) if checks[:public_interface]

            details = counts(shape: shape, member: member)
            # Without declared keywords Ruby can convert keyword syntax to a
            # final positional hash. Do not claim an unsupported call then.
            positional_hash = details[:maximum].nil? || details[:supplied] < details[:maximum]
            accepts_keywords = member.parameters.any? { |kind, _| %i[key keyreq keyrest nokey].include?(kind) }
            return if shape[:keywords].any? && positional_hash && !accepts_keywords

            { source: 'declaration', criterion: 'public_interface', control: 'unsupported_arguments', observed_input: details }
          end

          def changed_literal(original:, proposal:, **)
            return unless original && original[:keywords].keys == proposal[:keywords].keys && original[:positional].size == proposal[:positional].size

            old = original[:positional] + original[:keywords].values
            new_values = proposal[:positional] + proposal[:keywords].values
            changes = old.each_index.reject do |index|
              same_input?(expected: old[index], actual: new_values[index])
            end
            return unless changes.one?

            index = changes.first
            return unless [old[index], new_values[index]].all? { |node| literal?(node: node) }

            count = original[:positional].size
            { source: 'syntax_tree', criterion: 'call_preserved', control: 'changed_literal',
              argument_kind: index < count ? 'positional' : 'keyword', argument_position: index < count ? index + 1 : index - count + 1 }
          end

          def literal?(node:, **)
            node in Prism::StringNode | Prism::SymbolNode | Prism::IntegerNode | Prism::FloatNode | Prism::TrueNode | Prism::FalseNode | Prism::NilNode
          end
        end
      end
    end
  end
end
