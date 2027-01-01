# frozen_string_literal: true

require 'legion/logging/helper'
require 'time'

module Legion
  module Extensions
    module Eval
      module Canary
        module Helpers
          # The collector may supply historical evidence in addition to the
          # final PR checks. Keep the histories independent: neither a closing
          # reference nor a later green run establishes that an issue is fixed.
          class TechnicalHistory
            include Legion::Logging::Helper

            def details(event:, **)
              if event[:kind] == 'open_issue'
                return {} unless dates?(row: event, observed: event[:occurred_at])

                return event.slice(:created_at, :state_reason, :reopened_at)
              end

              result = {}
              links = event[:issue_links]
              result[:issue_links] = links if links && links?(links: links, event: event)
              history = event[:check_history]
              result[:check_history] = history if history && checks?(history: history, merged_at: event[:occurred_at])
              result[:head_sha] = event[:head_sha] if result.any? && sha?(value: event[:head_sha])
              result
            end

            def links?(links:, event:, **)
              return false unless fields?(row: links, keys: %i[observed_at issues truncated])
              return false unless [true, false].include?(links[:truncated]) && timestamp?(value: links[:observed_at])
              return false if links[:observed_at] < event[:occurred_at]

              issues = links[:issues]
              return false unless issues.is_a?(Array) && issues.size <= 100 && issues.all?(Hash)
              return false unless issues.map { |issue| issue[:number] } == event[:closes]

              issues.all? { |issue| issue?(issue: issue, repository: event[:repository], observed: links[:observed_at]) }
            end

            def issue?(issue:, repository:, observed:, **)
              return false unless fields?(row: issue, keys: %i[number state created_at closed_at reopened_at state_reason closer])
              return false unless dates?(row: issue, observed: observed)
              return !issue[:closed_at] && !issue[:closer] if issue[:state] == 'OPEN'
              return false unless issue[:state] == 'CLOSED' && timestamp?(value: issue[:closed_at])
              return false unless issue[:closed_at].between?(issue[:created_at], observed)
              return false if issue[:reopened_at] && issue[:reopened_at] > issue[:closed_at]

              closer?(closer: issue[:closer], repository: repository, observed: observed, created: issue[:created_at])
            end

            def closer?(closer:, repository:, observed:, created:, **)
              return true if closer.nil?

              fields?(row: closer, keys: %i[repository number sha at]) && closer[:repository] == repository &&
                (closer[:number].nil? || positive?(value: closer[:number])) && sha?(value: closer[:sha]) &&
                timestamp?(value: closer[:at]) && closer[:at].between?(created, observed)
            end

            def dates?(row:, observed:, **)
              return false unless timestamp?(value: row[:created_at]) && row[:created_at] <= observed
              return false unless row[:state_reason].nil? || %w[COMPLETED NOT_PLANNED REOPENED DUPLICATE].include?(row[:state_reason])

              row[:reopened_at].nil? || (timestamp?(value: row[:reopened_at]) && row[:reopened_at].between?(row[:created_at], observed))
            end

            def checks?(history:, merged_at:, **)
              return false unless fields?(row: history, keys: %i[total examined truncated incomplete episodes])
              return false unless history.values_at(:truncated, :incomplete).all? { |flag| [true, false].include?(flag) }

              examined = history[:examined]
              return false unless positive?(value: examined) && examined <= 100 && positive?(value: history[:total])
              return false if examined > history[:total] || (examined < history[:total] && !history[:truncated])

              episodes = history[:episodes]
              return false unless episodes.is_a?(Array) && episodes.size <= 100

              seen = {}
              return false unless episodes.all? { |episode| episode?(episode: episode, merged_at: merged_at, examined: examined, seen: seen) }

              seen.keys.map(&:last).uniq.size <= examined
            end

            def episode?(episode:, merged_at:, examined:, seen:, **)
              return false unless fields?(row: episode, keys: %i[workflow_id check_name failures recovery])
              return false unless episode.values_at(:workflow_id, :check_name).all? do |name|
                name.is_a?(String) && name.bytesize.between?(1, 256) && name.valid_encoding? && !name.match?(/[[:cntrl:]]/)
              end

              failures = episode[:failures]
              return false unless failures.is_a?(Array) && failures.size.between?(1, examined)

              key = episode.values_at(:workflow_id, :check_name)
              outcomes = %w[FAILURE TIMED_OUT]
              failures.all? do |row|
                fields?(row: row, keys: %i[sha completed_at conclusion]) && outcomes.include?(row[:conclusion]) &&
                  observation?(row: row, key: key, seen: seen, merged_at: merged_at)
              end && recovered?(episode: episode, key: key, seen: seen, merged_at: merged_at)
            end

            def recovered?(episode:, key:, seen:, merged_at:, **)
              row = episode[:recovery]
              return true if row.nil?

              fields?(row: row, keys: %i[sha completed_at]) && observation?(row: row, key: key, seen: seen, merged_at: merged_at) &&
                episode[:failures].all? { |failure| failure[:completed_at] < row[:completed_at] }
            end

            def observation?(row:, key:, seen:, merged_at:, **)
              return false unless sha?(value: row[:sha]) && timestamp?(value: row[:completed_at]) && row[:completed_at] <= merged_at
              return false if seen[[key, row[:sha]]]

              seen[[key, row[:sha]]] = true
            end

            def fields?(row:, keys:, **)
              row.is_a?(Hash) && row.size == keys.size && (row.keys - keys).empty?
            end

            def positive?(value:, **) = value.is_a?(Integer) && value.positive?
            def sha?(value:, **) = value.is_a?(String) && value.match?(/\A[0-9a-f]{40}\z/)

            def timestamp?(value:, **)
              value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/) && Time.iso8601(value).utc?
            rescue ArgumentError => e
              handle_exception(e, level: :warn, operation: :read_technical_timestamp)
              false
            end
          end
        end
      end
    end
  end
end
