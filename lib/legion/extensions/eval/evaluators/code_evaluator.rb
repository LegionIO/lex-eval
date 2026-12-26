# frozen_string_literal: true

require 'legion/json'
require 'legion/logging'
require 'legion/extensions/eval/evaluators/base'

module Legion
  module Extensions
    module Eval
      module Evaluators
        class CodeEvaluator < Legion::Extensions::Eval::Evaluators::Base
          include Legion::JSON::Helper
          include Legion::Logging::Helper

          def evaluate(output:, **)
            checks = @config[:checks]
            unless checks.is_a?(Array) && checks.any? && checks.all? { |check| configured?(check: check) }
              return { score: 0.0, passed: false, failures: [:no_checks], reason: :unverified_checks }
            end

            failures = checks.reject { |check| run_check(check, output.to_s) }
            score = (checks.size - failures.size).fdiv(checks.size)
            { score: score, passed: failures.empty?, failures: failures.map { |c| c[:name] || c[:type] } }
          end

          private

          def configured?(check:)
            return false unless check.is_a?(Hash)

            case check[:type].to_s
            when 'regex' then check[:pattern].is_a?(Regexp) || (check[:pattern].is_a?(String) && !check[:pattern].empty?)
            when 'keyword_contains'
              keywords = Array(check[:keywords])
              keywords.any? && keywords.all? { |word| word.is_a?(String) && !word.empty? }
            when 'min_length', 'max_length' then check[:length].is_a?(Integer) && check[:length] >= 0
            else !check[:type].to_s.empty?
            end
          end

          def run_check(check, output)
            case check[:type].to_s
            when 'regex'             then output.match?(Regexp.new(check[:pattern]))
            when 'keyword_contains'  then Array(check[:keywords]).all? { |k| output.include?(k) }
            when 'min_length'        then output.length >= check[:length]
            when 'max_length'        then output.length <= check[:length]
            when 'json_valid'        then valid_json?(output)
            else false
            end
          end

          def valid_json?(str)
            return false if str.strip.empty?

            json_load(str)
            true
          rescue Legion::JSON::ParseError => e
            # JSON parsers can quote a private fragment of the evaluated output.
            quoted = e.message.scan(/'([^']+)'/).flatten.any? { |part| str.include?(part) }
            e = e.exception('invalid JSON evaluation output') if quoted || e.message.include?(str)
            handle_exception(e, level: :warn, operation: :validate_json)
            false
          end
        end
      end
    end
  end
end
