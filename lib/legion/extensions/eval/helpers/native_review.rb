# frozen_string_literal: true

module Legion
  module Extensions
    module Eval
      module Helpers
        # Optional native logical-review API compatibility and terminal facts.
        # This contract says nothing about provider HTTP retry counts.
        module NativeReview
          MINIMUM_VERSION = '0.16.91'
          COMPLETE_STOPS = %w[end_turn stop_sequence stop].freeze

          def self.available?(**)
            producer = Gem.loaded_specs['legion-llm']
            defined?(Legion::LLM::Helper) && producer && producer.version >= Gem::Version.new(MINIMUM_VERSION)
          end

          def self.retry_bound?(**)
            policy = Legion::Settings.dig(:llm, :structured_output)
            policy.is_a?(Hash) && policy[:retry_on_parse_failure] == false && policy[:max_retries].is_a?(Integer) && policy[:max_retries].zero?
          end

          def self.receipt_valid?(metadata:, provider:, instance:, model:, max_tokens:, **)
            return false unless metadata.is_a?(Hash) && metadata[:request_id].is_a?(String) && !metadata[:request_id].strip.empty?
            return false unless %i[routing stop output_limit tokens].all? { |key| metadata[key].is_a?(Hash) }
            return false unless COMPLETE_STOPS.include?(metadata[:stop][:reason].to_s)

            pins = { provider: provider, instance: instance, model: model }.compact
            return false unless pins.all? { |key, value| metadata[:routing][key].to_s == value.to_s }
            return false unless %i[provider instance model].all? { |key| !metadata[:routing][key].to_s.strip.empty? }

            limits_valid?(limits: metadata[:output_limit], output: metadata[:tokens][:output], max_tokens: max_tokens)
          end

          def self.limits_valid?(limits:, output:, max_tokens:)
            requested, effective = limits.values_at(:requested_max_tokens, :effective_max_tokens)
            requested.is_a?(Integer) && requested.positive? && effective.is_a?(Integer) && effective.between?(1, requested) &&
              (max_tokens.nil? || requested == max_tokens) && output.is_a?(Integer) && output.between?(1, effective)
          end
          private_class_method :limits_valid?
        end
      end
    end
  end
end
