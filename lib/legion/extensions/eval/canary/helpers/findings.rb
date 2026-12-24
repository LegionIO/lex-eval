# frozen_string_literal: true

require 'legion/data'
require 'legion/json'
require 'legion/extensions/eval/settings'
require 'legion/extensions/eval/canary/helpers/technical_event'

module Legion
  module Extensions
    module Eval
      module Canary
        module Helpers
          # Re-derive the finding from the recorded source before trusting a
          # completed child. A task ID, a title or a claimed grade is not proof.
          class Findings
            include Legion::JSON::Helper
            include Legion::Logging::Helper

            def initialize(**)
              @policy = Legion::Extensions::Eval.settings[:canary]
              return unless @policy[:enabled] == true

              unless @policy[:history_limit].is_a?(Integer) && @policy[:history_limit].between?(1, 1000) &&
                     @policy[:title_bytes].is_a?(Integer) && @policy[:title_bytes].between?(1, 200)
                raise ArgumentError, 'invalid eval.canary history_limit or title_bytes'
              end
            end

            def assess(repository:, events:, task_id:, context:, **)
              return skipped(reason: 'disabled') unless @policy[:enabled] == true
              return skipped(reason: 'data_unavailable') unless Legion::Data.connected?
              return skipped(reason: 'untracked') unless context.is_a?(Hash) && task_id.is_a?(Integer) && context[:task_id] == task_id

              relation = active_relationship
              return skipped(reason: 'inactive_relationship') unless relation

              task = Legion::Data::Model::Task[task_id]
              return skipped(reason: 'mismatched_task') unless executing?(task: task, context: context, relation: relation)

              row = finding(task: task, relation: relation, input: { repository: repository, events: events })
              row || skipped(reason: 'unverified_source')
            end

            def read(tenant_id:, since:, limit:, **)
              return { success: false, findings: [], reason: :disabled } unless @policy[:enabled] == true
              return { success: false, findings: [], reason: :data_unavailable } unless Legion::Data.connected?
              return { success: false, findings: [], reason: :invalid_scope } unless valid_scope?(tenant_id: tenant_id, since: since, limit: limit)

              relation = active_relationship
              return { success: false, findings: [], reason: :inactive_relationship } unless relation

              results = recent_tasks(tenant_id: tenant_id, relation: relation, since: since).filter_map do |task|
                expected = finding(task: task, relation: relation)
                next unless expected && task[:status] == expected[:status] && decode(value: task[:results]) == expected

                expected
              end
              # Backfill can arrive in reverse chronological order. Rank only
              # verified task records, before applying the caller's result limit.
              results.uniq! { |item| item.fetch(:event_id) }
              results.sort_by! { |item| [Time.iso8601(item.fetch(:occurred_at)), item.fetch(:task_id)] }
              { success: true, findings: results.reverse!.first([limit, @policy[:history_limit]].min) }
            end

            private

            def recent_tasks(tenant_id:, relation:, since:)
              fields = %i[id parent_id tenant_id function_id status cancelled_at function_args results]
              rows = Legion::Data::Model::Task.where(tenant_id: tenant_id, relationship_id: relation.id, function_id: relation[:action_id],
                                                     status: %w[task.completed task.failed task.skipped], cancelled_at: nil).exclude(results: nil)
              # SQLite stores the task time as a wall clock. Normalize the
              # reader's UTC cutoff before Sequel removes the offset.
              cutoff = rows.db.timezone == :utc ? since.getutc : since.getlocal
              rows = rows.where(Sequel.function(:coalesce, :updated, :created) >= cutoff)
              parents = lambda do |tasks|
                tasks.where(tenant_id: tenant_id, function_id: relation[:trigger_id], status: 'task.completed', cancelled_at: nil).select(*fields)
              end
              rows.select(*fields).reverse_order(:id).limit(@policy[:history_limit]).eager(parent: parents).all
            end

            def skipped(reason:)
              { success: false, status: 'task.skipped', reason: reason, verified: false, score: nil }
            end

            def valid_scope?(tenant_id:, since:, limit:)
              return false unless tenant_id.nil? || (tenant_id.is_a?(String) && !tenant_id.strip.empty?)
              return false unless tenant_id == Legion::Settings.dig(:data, :tenant_id)

              since.is_a?(Time) && limit.is_a?(Integer) && limit.positive?
            end

            def active_relationship
              rows = Legion::Data::Model::Relationship.where(
                name: 'github.technical.eval', relationship_type: 'technical_canary', active: true, status: 'active', allow_new_chains: true,
                conditions: nil, transformation: nil, chain_id: nil, delay: 0
              ).limit(2).all
              return unless rows.one?

              row = rows.first
              return if row[:debug] || row[:engine] || row[:options]
              return unless target?(function: row.trigger, name: 'collect', extension: 'github', runner: 'Legion::Extensions::Github::Runners::TechnicalEvents')
              return unless target?(function: row.action, name: 'evaluate_change', extension: 'eval_canary',
                                    runner: 'Legion::Extensions::Eval::Canary::Runners::Technical')

              row
            end

            def target?(function:, name:, extension:, runner:)
              return false unless function && function[:name] == name && function[:active] && function[:remote_invocable]

              owner = function.runner
              owner && owner[:active] && owner[:namespace] == runner && owner.extension&.[](:active) && owner.extension[:name] == extension
            end

            def executing?(task:, context:, relation:)
              return false unless task && %w[task.queued task.running task.retry_pending].include?(task[:status])
              return false unless task[:relationship_id] == relation.id && task[:function_id] == relation[:action_id]

              context[:relationship_id] == relation.id && context[:parent_id] == task[:parent_id] && context[:tenant_id] == task[:tenant_id] &&
                context[:runner_class].to_s == relation.action.runner[:namespace] && context[:function].to_s == relation.action[:name]
            end

            def finding(task:, relation:, input: nil)
              parent = task.parent
              return unless parent && parent[:status] == 'task.completed' && parent[:function_id] == relation[:trigger_id]
              return unless task[:tenant_id] == parent[:tenant_id] && !task[:cancelled_at] && !parent[:cancelled_at]

              source = recorded_source(task: task, parent: parent)
              return unless source
              return if input && source.slice(:repository, :events) != input

              grade = Legion::Extensions::Eval::Canary::Helpers::TechnicalEvent.new.evaluate(
                repository: source[:repository], events: source[:events], title_bytes: @policy[:title_bytes]
              )
              grade&.merge(task_id: task.id, parent_id: parent.id, relationship_id: relation.id)
            end

            def recorded_source(task:, parent:)
              source = decode(value: parent[:results])
              return unless source && source[:success] == true && !source[:error] && source == decode(value: task[:function_args])
              return unless decode(value: parent[:function_args])&.fetch(:repository, nil) == source[:repository]

              source
            end

            def decode(value:)
              return unless value.is_a?(String) && !value.empty?

              result = json_load(value)
              result if result.is_a?(Hash)
            rescue Legion::JSON::ParseError => e
              handle_exception(e, level: :warn, operation: :read_technical_receipt)
              nil
            end
          end
        end
      end
    end
  end
end
