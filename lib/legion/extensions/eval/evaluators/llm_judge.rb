# frozen_string_literal: true

require 'legion/logging'
require 'legion/extensions/eval/evaluators/base'

module Legion
  module Extensions
    module Eval
      module Evaluators
        class LlmJudge < Legion::Extensions::Eval::Evaluators::Base
          include Legion::Logging::Helper

          JUDGE_SCHEMA = {
            type:       :object,
            properties: {
              score:       { type: :number, minimum: 0.0, maximum: 1.0,
                             description: 'Normalized score from 0.0 (worst) to 1.0 (best)' },
              passed:      { type:        :boolean,
                             description: 'Whether the output meets the quality threshold' },
              explanation: { type:        :string,
                             description: 'Brief explanation of the judgment' },
              evidence:    { type: :array, items: { type: :string },
                             description: 'Specific quotes or references supporting the judgment' }
            },
            required:   %i[score passed explanation]
          }.freeze

          def evaluate(input:, output:, expected: nil, **)
            if defined?(Legion::Telemetry::OpenInference)
              Legion::Telemetry::OpenInference.evaluator_span(template: name) do |_span|
                evaluate_impl(input: input, output: output, expected: expected)
              end
            else
              evaluate_impl(input: input, output: output, expected: expected)
            end
          end

          private

          def evaluate_impl(input:, output:, expected:)
            return unverified(reason: 'missing output') if output.to_s.strip.empty?
            return unverified(reason: 'missing reference') if @config[:requires_expected] && expected.to_s.strip.empty?

            prompt = render_template(input: input, output: output, expected: expected)
            return unverified(reason: 'missing evaluation criteria') if prompt.to_s.strip.empty?

            # The optional LLM can start after Eval is loaded.
            return unverified(reason: 'LLM helper unavailable') unless defined?(Legion::LLM::Helper)

            extend Legion::LLM::Helper unless is_a?(Legion::LLM::Helper)
            return unverified(reason: 'LLM unavailable') unless llm_connected?

            evaluate_structured(prompt: prompt)
          end

          def evaluate_structured(prompt:)
            log.unknown "action=gaia_llm_call source=lex-eval operation=judge api=structured input_bytes=#{prompt.bytesize}"
            result = llm_structured(
              messages: [{ role: 'user', content: prompt }], schema: JUDGE_SCHEMA, intent: { capability: :reasoning },
              caller: { extension: 'lex-eval', operation: 'judge',
                        requested_by: { type: :service, identity: 'eval', credential: :internal } }
            )
            return unverified(reason: 'incomplete structured response') unless result.is_a?(Hash) && result[:valid] == true && result[:data].is_a?(Hash)

            grade = result[:data]
            return unverified(reason: 'invalid judgment') unless valid_grade?(grade: grade)

            { score: grade[:score].to_f, passed: grade[:passed], explanation: grade[:explanation], evidence: grade.fetch(:evidence, []) }
          rescue NameError, TypeError, ArgumentError, FrozenError => e
            raise e
          rescue StandardError => e
            handle_exception(e, level: :warn, operation: :evaluate_structured)
            unverified(reason: 'structured evaluation failed')
          end

          def valid_grade?(grade:)
            score = grade[:score]
            return false unless score.is_a?(Numeric) && score.real? && score.finite? && score.between?(0, 1)
            return false unless [true, false].include?(grade[:passed])
            return false unless grade[:explanation].is_a?(String) && !grade[:explanation].strip.empty?

            evidence = grade.fetch(:evidence, [])
            evidence.is_a?(Array) && evidence.all?(String)
          end

          def unverified(reason:)
            { score: 0.0, passed: false, explanation: "evaluation error: #{reason}", evidence: [], reason: :unverified_judgment }
          end

          def render_template(input:, output:, expected:)
            if @config[:template].is_a?(String)
              values = { '{{input}}' => input.to_s, '{{output}}' => output.to_s, '{{expected}}' => expected.to_s }
              return @config[:template].gsub(/\{\{(?:input|output|expected)\}\}/, values)
            end
            return if @config[:criteria].to_s.strip.empty?

            "Criteria: #{@config[:criteria]}\nInput: #{input}\nOutput: #{output}\nExpected: #{expected}"
          end
        end
      end
    end
  end
end
