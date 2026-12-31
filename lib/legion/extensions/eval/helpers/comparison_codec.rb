# frozen_string_literal: true

require 'digest/sha2'
require 'legion/json/helper'

module Legion
  module Extensions
    module Eval
      module Helpers
        class CheckComparisonError < StandardError
          attr_reader :reason

          def initialize(reason:, **)
            @reason = reason.to_s
            super("check comparison: #{@reason}")
          end
        end

        module ComparisonCodec
          class << self
            include Legion::JSON::Helper

            def canonical(value:, **)
              case value
              when Hash
                result = {}
                value.each do |key, item|
                  name = key.to_s
                  reject!(reason: :duplicate_field) if result.key?(name)
                  result[name] = canonical(value: item)
                end
                result.sort.to_h
              when Array then value.map { |item| canonical(value: item) }
              when Symbol then value.to_s
              when String, Integer, TrueClass, FalseClass, NilClass then value
              when Float
                reject!(reason: :invalid_comparison_value) unless value.finite?
                value
              else reject!(reason: :invalid_comparison_value)
              end
            end

            def encode(value:, **)
              json_dump(canonical(value: value))
            end

            def digest(value:, **)
              Digest::SHA256.hexdigest(encode(value: value))
            end

            def checksum?(value:, **)
              value.is_a?(String) && value.match?(/\A[0-9a-f]{64}\z/)
            end

            def reject!(reason:, **)
              raise Legion::Extensions::Eval::Helpers::CheckComparisonError.new(reason: reason)
            end
          end
        end
      end
    end
  end
end
