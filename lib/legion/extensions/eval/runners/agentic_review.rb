# frozen_string_literal: true

require 'legion/logging'
require 'legion/extensions/eval/settings'
require 'legion/extensions/eval/helpers/native_review'

module Legion
  module Extensions
    module Eval
      module Runners
        module AgenticReview
          extend self
          include Legion::Logging::Helper

          REVIEW_SCHEMA = {
            type:       :object,
            properties: {
              confidence:     { type: :number, minimum: 0.0, maximum: 1.0 },
              recommendation: { type: :string, enum: %w[approve revise reject] },
              issues:         { type: :array, items: {
                type:       :object,
                properties: {
                  severity:    { type: :string, enum: %w[critical major minor nit] },
                  description: { type: :string },
                  location:    { type: :string }
                }
              } },
              explanation:    { type: :string }
            },
            required:   %i[confidence recommendation explanation]
          }.freeze

          def review_output(input:, output:, review_prompt: nil, model: nil, provider: nil, **options)
            controlled = !options[:instance].nil? || !options[:maximum_attempts].nil?
            if controlled && !Legion::Extensions::Eval::Helpers::NativeReview.available?
              return failed_review(reason: 'native_review_controls_unsupported').merge(status: :unsupported)
            end

            max_tokens = options[:max_tokens]
            # legion-llm is an optional host service and can start after Eval.
            return failed_review(reason: 'LLM helper unavailable') unless defined?(Legion::LLM::Helper)

            extend Legion::LLM::Helper unless is_a?(Legion::LLM::Helper)
            return failed_review(reason: 'LLM unavailable') unless llm_connected?

            if options[:maximum_attempts] && !Legion::Extensions::Eval::Helpers::NativeReview.retry_bound?
              return failed_review(reason: 'native_review_retry_policy_unsupported').merge(status: :unsupported)
            end

            prompt = build_review_message(review_prompt || default_review_prompt, input, output)
            log.info "action=llm_call source=lex-eval operation=agentic_review api=structured input_bytes=#{prompt.bytesize}"
            request = {
              messages: [{ role: 'user', content: prompt }], schema: REVIEW_SCHEMA,
              intent: { capability: :reasoning }, model: model, provider: provider,
              instance: options[:instance], maximum_attempts: options[:maximum_attempts],
              max_tokens: max_tokens, include_metadata: controlled || options[:include_metadata] == true,
              tools: [], tool_choice: { mode: :none }, debate: false,
              caller: { extension: 'lex-eval', operation: 'agentic_review',
                        requested_by: { type: :service, identity: 'eval', credential: :internal } }
            }
            review = parse_review_result(result: dispatch_review(request: request, bounded: !options[:maximum_attempts].nil?))
            if controlled && !review[:error] && !Legion::Extensions::Eval::Helpers::NativeReview.receipt_valid?(
              metadata: review[:metadata], provider: provider, instance: options[:instance], model: model, max_tokens: max_tokens
            )
              return failed_review(reason: 'native_review_receipt_unverified', metadata: review[:metadata]).merge(status: :unassessed)
            end

            review
          rescue NameError, TypeError, ArgumentError, FrozenError => e
            raise e
          rescue StandardError => e
            handle_exception(e, level: :warn, operation: :review_output)
            failed_review(reason: e.message)
          end

          def review_with_escalation(input:, output:, review_prompt: nil, model: nil, provider: nil, **)
            review = review_output(input: input, output: output, review_prompt: review_prompt,
                                   model: model, provider: provider, **)
            return review if review[:status] == :unsupported

            action, priority = determine_escalation(review: review)

            return review.merge(action: :auto_approve, escalated: false) if action == :auto_approve

            review.merge(action: action, escalated: true, priority: priority)
          end

          def review_experiment(input:, output_a:, output_b:, review_prompt: nil, model: nil, provider: nil, **)
            review_a = review_output(input: input, output: output_a, review_prompt: review_prompt,
                                     model: model, provider: provider, **)
            return { reviewed: false, status: :unsupported, reason: review_a[:explanation] } if review_a[:status] == :unsupported

            review_b = review_output(input: input, output: output_b, review_prompt: review_prompt,
                                     model: model, provider: provider, **)
            failed = [review_a, review_b].find { |review| review[:error] }
            return { reviewed: false, reason: failed[:explanation] } if failed

            conf_a = review_a[:confidence] || 0.0
            conf_b = review_b[:confidence] || 0.0
            delta = (conf_a - conf_b).round(3)

            winner = experiment_winner(left: review_a[:recommendation], right: review_b[:recommendation], delta:)

            { reviewed: true,
              winner:   winner,
              delta:    delta,
              review_a: review_a,
              review_b: review_b }
          rescue NameError, TypeError, ArgumentError, FrozenError => e
            raise e
          rescue StandardError => e
            handle_exception(e, level: :warn, operation: :review_experiment)
            { reviewed: false, reason: "experiment error: #{e.message}" }
          end

          private

          def dispatch_review(request:, bounded:)
            return llm_structured(**request) unless bounded

            Legion::Settings.with_overlay(llm: { structured_output: { retry_on_parse_failure: false, max_retries: 0 } }) do
              llm_structured(**request)
            end
          end

          def parse_review_result(result:)
            metadata = result.is_a?(Hash) && result[:metadata].is_a?(Hash) ? result[:metadata] : nil
            return failed_review(reason: 'missing structured response', metadata: metadata) unless result.is_a?(Hash)
            unless result[:valid] == true && result[:data].is_a?(Hash)
              return failed_review(reason: "structured output invalid: #{result[:error]}", metadata: metadata)
            end
            unless result[:data].keys.all? { |key| key.is_a?(String) || key.is_a?(Symbol) }
              return failed_review(reason: 'invalid review keys', metadata: metadata)
            end

            review = result[:data].transform_keys(&:to_sym).slice(*REVIEW_SCHEMA[:properties].keys)
            review[:metadata] = metadata if metadata
            return failed_review(reason: 'invalid review fields', metadata: metadata) unless valid_review?(review: review)

            review
          end

          # A confident rejection is still a rejection. Preserve the signed
          # confidence delta for callers comparing the original reviews.
          def experiment_winner(left:, right:, delta:)
            if left != right
              return :a if left == 'approve' || right == 'reject'

              return :b
            end
            return :tie unless left == 'approve'
            return :tie if delta.zero? || delta.abs < Legion::Extensions::Eval.settings[:review][:experiment_tie_margin]

            delta.positive? ? :a : :b
          end

          def valid_review?(review:)
            confidence = review[:confidence]
            return false unless confidence.is_a?(Numeric) && confidence.real? && confidence.finite? && confidence.between?(0, 1)
            return false unless REVIEW_SCHEMA[:properties][:recommendation][:enum].include?(review[:recommendation])
            return false unless review[:explanation].is_a?(String) && !review[:explanation].strip.empty?

            !review.key?(:issues) || review[:issues].is_a?(Array)
          end

          def failed_review(reason:, metadata: nil)
            log.warn "operation=review_output status=unavailable reason=#{reason}"
            result = { confidence: 0.0, recommendation: 'reject', issues: [], explanation: "review error: #{reason}", error: reason }
            result[:metadata] = metadata if metadata
            result
          end

          def determine_escalation(review:)
            policy = Legion::Extensions::Eval.settings[:review]
            return %i[full_review high] if review[:recommendation] == 'reject' || review[:confidence] < policy[:light_review_confidence]
            return [:auto_approve, nil] if review[:recommendation] == 'approve' && review[:confidence] >= policy[:auto_approve_confidence]

            %i[light_review low]
          end

          def build_review_message(review_prompt, input, output)
            "#{review_prompt}\n\n---\n\nInput: #{input}\n\nOutput to review: #{output}"
          end

          def default_review_prompt
            'You are a code and content reviewer. Assess the quality, correctness, and completeness ' \
              'of the output given the input. Identify any issues by severity.'
          end
        end
      end
    end
  end
end
