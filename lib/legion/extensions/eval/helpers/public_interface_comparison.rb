# frozen_string_literal: true

require 'digest/sha2'
require 'prism'
require 'legion/extensions/eval/helpers/source_comparison'

module Legion
  module Extensions
    module Eval
      module Helpers
        # The operator identifies the actual Ruby API and one call site.
        # Source text supplies neither a class to load nor a method to invoke.
        class PublicInterfaceComparison
          include Legion::Extensions::Eval::Helpers::SourceComparison

          METHOD = Legion::Extensions::Eval::Helpers::SourceComparison::INTERFACE

          def initialize(public_interface:, **)
            return unless public_interface in { path: String, line: Integer, receiver: Symbol, method: UnboundMethod, **nil }

            @path = public_interface[:path].dup.freeze
            @line = public_interface[:line]
            @receiver = public_interface[:receiver]
            @method = public_interface[:method]
          end

          private

          def trusted?
            return false unless @method && @line.positive? && valid_path?(path: @path)
            return false unless @receiver.to_s.ascii_only? && @receiver.to_s.match?(/\A[a-z_]\w*\z/)
            return false if @method.source_location.nil? && @method.arity.negative?

            owner = @method.owner
            owner.is_a?(Class) && owner.public_method_defined?(@method.name) &&
              owner.public_instance_method(@method.name) == @method && owner.instance_method(:method_missing).owner == BasicObject
          end

          def valid_path?(path:)
            valid_text?(text: path) && path.match?(%r{\A(?:[\w-]+/)*[\w-]+\.rb\z})
          end

          def analyze(sources:)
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

          def control_error(baseline:, reviewed:, original:, **)
            return :invalid_measurement unless trusted?
            return :invalid_baseline unless baseline[:status] == :failed && baseline[:checks][:call_preserved]

            owner = @method.owner
            name = original[:site][:member]
            return :invalid_baseline if owner.method_defined?(name) || owner.private_method_defined?(name)
            return :invalid_reference unless reviewed[:passed]

            nil
          end

          def measure(files:, original:)
            present = !files.nil? && !original.nil?
            scope = present && files[:digests].key?(@path) && files[:digests].keys.sort == original[:digests].keys.sort
            syntax = scope && files[:syntax]
            checks = {
              scope: scope, syntax: syntax,
              call_preserved: syntax && preserved?(files: files, original: original),
              public_interface: syntax && supported?(site: files[:site])
            }
            status = checks.values.all? ? :passed : :failed
            status = :unassessed unless present && trusted?
            { status: status, passed: status == :passed, checks: checks, source_digests: files ? files[:digests] : {} }
          end

          def preserved?(files:, original:)
            return false unless files[:digests].except(@path) == original[:digests].except(@path)

            current = files[:site]
            previous = original[:site]
            return false unless current && previous && current[:surroundings] == previous[:surroundings]

            arguments = previous[:arguments]
            current[:receiver] == previous[:receiver] && (current[:arguments] in ^arguments)
          end

          # Inspect complete statements only. A method name in a string,
          # argument, comment or unrelated receiver cannot stand in for a call.
          def call_site(program:, source:)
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
            sites.first if sites.one?
          end

          def recognize(call:, source:)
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
              receiver:     member.receiver.type,
              direct:       member.equal?(call),
              arguments:    call.arguments,
              surroundings: [source.byteslice(0...range.start_offset), source.byteslice(range.end_offset..)]
            }
          end

          def ordinary?(node:)
            node.is_a?(Prism::CallNode) && node.call_operator == '.' && !node.block && node.message == node.name.to_s
          end

          def receiver?(node:)
            (node.is_a?(Prism::LocalVariableReadNode) || (node.is_a?(Prism::CallNode) && node.variable_call?)) && node.name == @receiver
          end

          def supported?(site:)
            return false unless site && site[:direct] && site[:member] == @method.name

            values = site[:arguments]&.arguments.to_a.dup
            keywords = values.pop if values.last.is_a?(Prism::KeywordHashNode)
            return false if values.any? { |value| value.is_a?(Prism::SplatNode) || value.is_a?(Prism::ForwardingArgumentsNode) }

            params = @method.parameters
            required = params.count { |kind, _| kind == :req }
            optional = params.count { |kind, _| kind == :opt }
            return false if values.size < required || (values.size > required + optional && params.none? { |kind, _| kind == :rest })

            compatible_keywords?(keywords: keywords, params: params)
          end

          def compatible_keywords?(keywords:, params:)
            names = keywords&.elements.to_a.map do |entry|
              return false unless entry.is_a?(Prism::AssocNode) && entry.key.is_a?(Prism::SymbolNode)

              entry.key.unescaped
            end
            return false unless names.uniq == names

            required = params.filter_map { |kind, key| key.to_s if kind == :keyreq }
            optional = params.filter_map { |kind, key| key.to_s if kind == :key }
            (required - names).empty? && ((names - required - optional).empty? || params.any? { |kind, _| kind == :keyrest })
          end
        end
      end
    end
  end
end
