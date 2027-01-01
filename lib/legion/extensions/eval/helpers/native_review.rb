# frozen_string_literal: true

module Legion
  module Extensions
    module Eval
      module Helpers
        # Optional native logical-review API compatibility and terminal facts.
        # This contract says nothing about provider HTTP retry counts.
        module NativeReview
          MINIMUM_VERSION = '0.16.41'
          COMPLETE_STOPS = %w[end_turn stop_sequence stop].freeze

          def self.available?(**)
            producer = Gem.loaded_specs['legion-llm']
            producer && producer.version >= Gem::Version.new(MINIMUM_VERSION) && defined?(Legion::LLM::Inference::Response)
          end

          def self.typed_response?(response:, **)
            response.is_a?(Legion::LLM::Inference::Response)
          end

          def self.content(response:, **)
            message = response.message
            message.is_a?(Hash) ? message[:content] || message['content'] : message
          end

          def self.metadata(response:, **)
            {
              request_id: response.request_id,
              routing:    response.routing,
              tokens:     response.tokens,
              stop:       response.stop
            }
          end

          def self.receipt_valid?(metadata:, provider:, instance:, model:, **)
            return false unless metadata.is_a?(Hash) && metadata[:request_id].is_a?(String) && !metadata[:request_id].strip.empty?
            return false unless %i[routing stop tokens].all? { |key| metadata[key].is_a?(Hash) }
            return false unless COMPLETE_STOPS.include?(metadata[:stop][:reason].to_s)

            pins = { provider: provider, instance: instance, model: model }.compact
            return false unless pins.all? { |key, value| metadata[:routing][key].to_s == value.to_s }
            return false unless %i[provider instance model].all? { |key| !metadata[:routing][key].to_s.strip.empty? }

            metadata[:tokens][:output].is_a?(Integer) && metadata[:tokens][:output].positive?
          end
        end
      end
    end
  end
end
