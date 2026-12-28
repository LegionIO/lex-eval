# frozen_string_literal: true

require 'time'
require 'legion/logging/helper'
require 'legion/extensions/eval/canary/helpers/technical_history'

module Legion
  module Extensions
    module Eval
      module Canary
        module Helpers
          # A merged change and its CI result are different facts. Only the
          # collector's complete, required pull-request checks earn a grade.
          class TechnicalEvent
            include Legion::Logging::Helper

            # Match the collector's path policy without requiring GitHub to be
            # loaded when re-deriving a stored grade.
            SENSITIVE_PATH = %r{(?:\A|[._/-])(?:env|git|ssh|netrc|npmrc|pypirc|id_rsa|id_ed25519|credentials?|secrets?|
                              passwords?|tokens?|api[_-]?keys?|private[_-]?keys?|pem|p12|pfx|key)(?:[._/-]|\z)|
                              gh[pousr]_|github_pat_|AKIA[A-Z0-9]{16}}ix
            SELF_WORK_PATH = %r{(?<![a-z0-9])(?:gaia|agentic|mind[-_]?growth|synapse|coldstart|lex[-_](?:tick|extinction|mesh|privatecore)|
                              technical[-_]?(?:events|canary)|auto[-_]?generated|bot[-_]?generated)(?![a-z0-9])|
                              \A(?:trial|canary|autofix)(?:\z|[-_/])}ix
            private_constant :SENSITIVE_PATH, :SELF_WORK_PATH

            def evaluate(repository:, events:, title_bytes:, **)
              return unless repository.is_a?(String) && repository.match?(%r{\A[\w.-]+/[\w.-]+\z})
              return unless events.is_a?(Array) && events.size == 1 && events.first.is_a?(Hash)

              event = events.first
              return unless identified?(repository: repository, event: event)

              label = event[:title].byteslice(0, title_bytes).scrub('').gsub(/[[:cntrl:]]/, ' ').strip
              return if label.empty?

              fields = event.slice(:repository, :kind, :number, :source_id, :revision, :event_id, :occurred_at, :url)
              fields.merge!(Legion::Extensions::Eval::Canary::Helpers::TechnicalHistory.new.details(event: event))
              # Preserve the exact shape of receipts created before provenance was recorded.
              fields[:origin_status] = event[:origin_status] == 'screened' ? 'screened' : 'unverified' if event.key?(:origin_status)
              measurement = measure(event: event)
              if measurement[:verified] && fields[:origin_status] == 'screened' && valid_changed_paths?(paths: event[:changed_paths])
                fields[:changed_paths] = event[:changed_paths]
              end
              fields.merge(case_id: event[:source_id], candidate_id: event[:revision], evidence_id: event[:event_id],
                           title: label, closes: event.fetch(:closes, [])).merge(measurement)
            end

            private

            def identified?(repository:, event:)
              return false unless event[:repository] == repository && event[:source] == 'github'
              return false unless event[:title].is_a?(String) && event[:title].valid_encoding?
              return false unless event[:number].is_a?(Integer) && event[:number].positive?
              return false unless event[:occurred_at].is_a?(String) && Time.iso8601(event[:occurred_at]).utc?
              return false unless event[:revision].is_a?(String) && event[:event_id] == "#{event[:source_id]}:#{event[:revision]}"

              case event[:kind]
              when 'open_issue' then issue?(event: event, repository: repository)
              when 'merged_pull_request' then merged?(event: event, repository: repository)
              else false
              end
            rescue ArgumentError => e
              handle_exception(e, level: :warn, operation: :read_technical_event)
              false
            end

            def issue?(event:, repository:)
              event[:state] == 'OPEN' && event[:source_id] == "github:#{repository}:issue:#{event[:number]}" &&
                event[:url] == "https://github.com/#{repository}/issues/#{event[:number]}" &&
                event[:revision] == event[:occurred_at] && !event.key?(:closes)
            end

            def merged?(event:, repository:)
              event[:state] == 'MERGED' && event[:source_id] == "github:#{repository}:pull:#{event[:number]}" &&
                event[:url] == "https://github.com/#{repository}/pull/#{event[:number]}" && event[:revision].match?(/\A[0-9a-f]{40}\z/) &&
                event[:closes].is_a?(Array) && event[:closes].size <= 100 && event[:closes].uniq.size == event[:closes].size &&
                event[:closes].all? { |number| number.is_a?(Integer) && number.positive? }
            end

            # The collector emits only complete, sorted lists. Never normalize
            # a partial or malformed list into a different piece of evidence.
            def valid_changed_paths?(paths:)
              return false unless paths.is_a?(Array) && paths.size.between?(1, 400)

              bytes = 0
              previous = ''
              paths.each do |path|
                return false unless safe_repository_path?(path: path) && path > previous

                bytes += path.bytesize
                return false if bytes > 16_384

                previous = path
              end
              true
            end

            def safe_repository_path?(path:)
              return false unless path.is_a?(String) && path.bytesize.between?(1, 256) && path.ascii_only?
              return false unless path.match?(%r{\A[\w.-]+(?:/[\w.-]+)*\z}) && !path.match?(%r{(?:\A|/)\.{1,2}(?:/|\z)})

              !path.match?(SENSITIVE_PATH) && !path.match?(SELF_WORK_PATH)
            end

            def measure(event:)
              neutral = { success: false, status: 'task.skipped', verified: false, score: nil, checks: nil }
              return neutral.merge(reason: 'open_issue') if event[:kind] == 'open_issue'

              head = event[:head_sha]
              counts = event[:checks]
              return neutral.merge(reason: 'missing_checks') unless head.is_a?(String) && head.match?(/\A[0-9a-f]{40}\z/) && counts.is_a?(Hash)

              checked = counts.slice(:passed, :failed, :pending, :skipped)
              unless checked.size == 4 && checked.values.all? { |value| value.is_a?(Integer) && !value.negative? }
                return neutral.merge(reason: 'invalid_checks')
              end

              evidence = { checks: checked, head_sha: head }
              if checked[:pending].positive? || (checked[:failed].zero? && (checked[:passed].zero? || checked[:skipped].positive?))
                return neutral.merge(evidence, reason: 'incomplete_checks')
              end

              if checked[:failed].positive?
                evidence.merge(success: false, status: 'task.failed', verified: true, score: 0.0, reason: 'required_checks_failed')
              else
                evidence.merge(success: true, status: 'task.completed', verified: true, score: 1.0, reason: 'required_checks_passed')
              end
            end
          end
        end
      end
    end
  end
end
