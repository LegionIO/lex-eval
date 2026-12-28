# frozen_string_literal: true

require 'prism'

module Legion
  module Extensions
    module Eval
      module Evaluators
        class SecurityEvaluator
          DYNAMIC_CODE_METHODS = %i[eval class_eval module_eval instance_eval instance_exec].freeze

          DANGEROUS_PATTERNS = {
            shell_execution:    /\b(?:system|exec|spawn|fork|popen|Open3)\s*\(/,
            backtick_execution: /`[^`]+`/,
            file_deletion:      /\b(?:FileUtils\.rm|FileUtils\.rm_rf|File\.delete|File\.unlink)\b/,
            unsafe_require:     /\brequire\s+[^'"]/,
            dynamic_dispatch:   /\.(?:send|public_send|__send__)\s*\([^:'"]/
          }.freeze

          def check(code:)
            flagged = dynamic_code_calls(code: code)

            code.each_line.with_index(1) do |line, line_num|
              DANGEROUS_PATTERNS.each do |pattern_name, regex|
                match = line.match(regex)
                next unless match

                flagged << {
                  pattern: pattern_name,
                  line:    line_num,
                  match:   match[0].strip
                }
              end
            end

            { passed: flagged.empty?, flagged: flagged }
          end

          private

          def dynamic_code_calls(code:)
            nodes = [Prism.parse(code).value]
            flagged = []
            nodes.each do |node|
              nodes.concat(node.compact_child_nodes)
              next unless node.is_a?(Prism::CallNode) && DYNAMIC_CODE_METHODS.include?(node.name)

              flagged << { pattern: :dynamic_code_execution, line: node.message_loc.start_line, match: node.message }
            end
            flagged
          end
        end
      end
    end
  end
end
