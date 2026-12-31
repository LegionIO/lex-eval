# frozen_string_literal: true

require 'legion/data'
require 'legion/json'
require 'legion/extensions/eval/canary'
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
              return unless Legion::Extensions::Eval::Canary.data_required?

              @policy = Legion::Extensions::Eval.settings[:canary]
              unless @policy[:history_limit].is_a?(Integer) && @policy[:history_limit].between?(1, 1000) &&
                     @policy[:title_bytes].is_a?(Integer) && @policy[:title_bytes].between?(1, 200)
                raise ArgumentError, 'invalid eval.canary history_limit or title_bytes'
              end
            end

            def assess(repository:, events:, task_id:, context:, **)
              return skipped(reason: 'disabled') unless @policy && Legion::Extensions::Eval::Canary.data_required?
              return skipped(reason: 'data_unavailable') unless Legion::Data.connected?
              return skipped(reason: 'untracked') unless context.is_a?(Hash) && task_id.is_a?(Integer) && context[:task_id] == task_id

              relation = active_relationship
              return skipped(reason: 'inactive_relationship') unless relation

              task = Legion::Data::Model::Task[task_id]
              return skipped(reason: 'mismatched_task') unless executing?(task: task, context: context, relation: relation)

              row = finding(task: task, relation: relation, input: { repository: repository, events: events })
              row&.fetch(:grade) || skipped(reason: 'unverified_source')
            end

            def read(tenant_id:, since:, limit:, independent_only: false, **)
              return { success: false, findings: [], reason: :disabled } unless @policy && Legion::Extensions::Eval::Canary.data_required?
              return { success: false, findings: [], reason: :data_unavailable } unless Legion::Data.connected?
              return unavailable_task_persistence unless task_results_supported?
              unless [true, false].include?(independent_only) && valid_scope?(tenant_id: tenant_id, since: since, limit: limit)
                return { success: false, findings: [], reason: :invalid_scope }
              end

              relation = active_relationship
              return { success: false, findings: [], reason: :inactive_relationship } unless relation

              rows = ordered_findings(tenant_id: tenant_id, relation: relation, since: since)
              # A newer unverified revision supersedes any screened predecessor.
              rows.uniq! { |row| row[:grade][:source_id] } if independent_only
              results = rows.lazy.filter_map do |row|
                status = origin_status(tenant_id: tenant_id, **row)
                next if independent_only && status != 'screened'

                finding = row[:grade].merge(origin_status: status)
                # Paths describe a screened source. Strip them on any downgrade
                # so an unverified origin cannot carry scope metadata.
                finding.delete(:changed_paths) if status != 'screened'
                finding
              end
              { success: true, findings: results.first([limit, @policy[:history_limit]].min) }
            end

            private

            def task_results_supported?
              Legion::Data::Model::Task.columns.include?(:results)
            rescue NameError, TypeError, ArgumentError, FrozenError => e
              raise e
            rescue StandardError => e
              handle_exception(e, level: :warn, operation: :task_persistence_probe)
              false
            end

            def unavailable_task_persistence
              log.warn 'operation=technical_findings status=unavailable reason=task_results_unavailable requirement=lex-tasker:fix/tasker-runtime-compatibility'
              { success: false, status: 'unavailable', findings: [], reason: :task_results_unavailable }
            end

            def ordered_findings(tenant_id:, relation:, since:)
              rows = recent_tasks(tenant_id: tenant_id, relation: relation, since: since).filter_map do |task|
                row = finding(task: task, relation: relation)
                next unless row && task[:status] == row[:grade][:status]

                stored = decode(value: task[:results])
                # A mixed-version pair can still prove the grade. Require exact
                # agreement on origin as well before considering independent use.
                next unless stored

                # Historical receipts may omit paths that the collector supplied.
                # Preserve that omission instead of inventing scope on a reread.
                grade = stored.key?(:changed_paths) ? row[:grade] : row[:grade].except(:changed_paths)
                next unless stored.except(:origin_status) == grade.except(:origin_status)

                row.merge(grade: grade, matching_origin: stored == grade)
              end
              rows.uniq! { |row| row[:grade][:event_id] }
              # Backfill can arrive in reverse chronological order.
              rows.sort_by! { |row| [Time.iso8601(row[:grade][:occurred_at]), row[:grade][:task_id]] }.reverse!
            end

            def origin_status(grade:, event:, matching_origin:, tenant_id:)
              return 'unverified' unless matching_origin
              return 'unverified' if grade[:kind] == 'merged_pull_request' && !grade[:head_sha]

              legacy = !event.key?(:origin_status) && !event.key?(:origin_policy)
              return 'unverified' unless legacy || grade[:origin_status] == 'screened'
              return legacy ? 'unverified' : 'screened' unless defined?(Legion::Extensions::Github::Helpers::TechnicalOrigin)

              # Only the loaded collector can recheck its own policy and local
              # evidence. Never load GitHub, refetch source or modify receipts.
              result = Legion::Extensions::Github::Helpers::TechnicalOrigin.read(
                event: event, tenant_id: tenant_id, parent_id: grade[:parent_id]
              )
              result.is_a?(Hash) && result[:origin_status] == 'screened' ? 'screened' : 'unverified'
            rescue NameError, TypeError, ArgumentError, FrozenError => e
              raise e
            rescue StandardError => e
              handle_exception(e, level: :warn, operation: :read_technical_origin)
              'unverified'
            end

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
              return unless grade

              { grade: grade.merge(task_id: task.id, parent_id: parent.id, relationship_id: relation.id), event: source[:events].first }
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
