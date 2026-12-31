# frozen_string_literal: true

require 'legion/data/local'
require 'legion/data/models/local'

module Legion
  module Data
    module Model
      module Local
        module Eval
          class AnnotationItem < Legion::Data::Local.model(:annotation_items)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            many_to_one :queue, class: 'Legion::Data::Model::Local::Eval::AnnotationQueue', key: :queue_id

            module Persistence
              include Legion::Logging::Helper

              def current_store?(database_path:, **)
                Legion::Data::Local.connected? && Legion::Data::Local.db_path == database_path && db.equal?(Legion::Data::Local.connection)
              end

              def queue_record(name:, database_path:, **)
                return unless current_store?(database_path: database_path)

                queues = Legion::Data::Model::Local::Eval::AnnotationQueue.on
                return unless queues.db.equal?(db)

                row = queues.queue(name: name, database_path: database_path)
                row if current_store?(database_path: database_path)
              end

              def enqueue(queue_name:, items:, database_path:, **)
                queue = queue_record(name: queue_name, database_path: database_path)
                return { success: false, error: 'annotation_store_unavailable' } unless current_store?(database_path: database_path)
                return { success: false, error: 'queue_not_found' } unless queue

                ids = []
                items.each do |item|
                  break unless current_store?(database_path: database_path)

                  ids << insert(item.slice(:input, :output, :context, :span_id, :experiment_id).merge(
                                  queue_id: queue[:id], status: 'pending', created_at: Time.now.utc
                                ))
                end
                complete = ids.size == items.size && current_store?(database_path: database_path)
                result = { success: complete, enqueued: ids.size, item_ids: ids, queue: queue_name }
                complete ? result : result.merge(incomplete: true, error: 'annotation_store_changed')
              rescue Sequel::DatabaseError, Sequel::PoolTimeout => e
                Legion::Data::Model::Local::Eval::AnnotationItem.handle_exception(e, level: :warn, operation: :enqueue_annotations)
                { success: false, incomplete: true, error: 'annotation_enqueue_incomplete', enqueued: nil,
                  confirmed_enqueued: ids&.size || 0, item_ids: ids || [], queue: queue_name }
              end

              def assign_pending(queue_name:, annotator:, count:, database_path:, **)
                queue = queue_record(name: queue_name, database_path: database_path)
                return { success: false, error: 'annotation_store_unavailable' } unless current_store?(database_path: database_path)
                return { success: false, error: 'queue_not_found' } unless queue

                pending = naked.where(queue_id: queue[:id], status: 'pending').order(:id).limit(count).all
                values = { status: 'assigned', assigned_to: annotator, assigned_at: Time.now.utc }
                assigned = []
                pending.each do |item|
                  break unless current_store?(database_path: database_path)

                  # The existing row and pending state are the claim. A lost
                  # conditional update cannot assign a second annotator.
                  changed = where(id: item[:id], queue_id: queue[:id], status: 'pending').update(values)
                  assigned << item.merge(values) if changed.positive?
                end
                result = { success: current_store?(database_path: database_path), assigned: assigned.size, items: assigned }
                result[:success] ? result : result.merge(incomplete: true, error: 'annotation_store_changed')
              end

              def complete(item_id:, label_score:, database_path:, label_category: nil, explanation: nil, **)
                return { success: false, error: 'annotation_store_unavailable' } unless current_store?(database_path: database_path)

                changed = where(id: item_id).update(status: 'completed', label_score: label_score, label_category: label_category,
                                                    explanation: explanation, completed_at: Time.now.utc)
                return { success: false, completed: false, item_id: item_id, error: 'item_not_found' } if changed.zero?
                unless current_store?(database_path: database_path)
                  return { success: false, incomplete: true, completed: true, item_id: item_id, error: 'annotation_store_changed' }
                end

                { success: true, completed: true, item_id: item_id }
              end

              def skip(item_id:, database_path:, reason: nil, **)
                return { success: false, error: 'annotation_store_unavailable' } unless current_store?(database_path: database_path)

                changed = where(id: item_id).update(status: 'skipped', explanation: reason, completed_at: Time.now.utc)
                return { success: false, skipped: false, item_id: item_id, error: 'item_not_found' } if changed.zero?
                unless current_store?(database_path: database_path)
                  return { success: false, incomplete: true, skipped: true, item_id: item_id, error: 'annotation_store_changed' }
                end

                { success: true, skipped: true, item_id: item_id }
              end

              def counts(queue_name:, database_path:, **)
                queue = queue_record(name: queue_name, database_path: database_path)
                return { success: false, error: 'annotation_store_unavailable' } unless current_store?(database_path: database_path)
                return { success: false, error: 'queue_not_found' } unless queue

                groups = naked.where(queue_id: queue[:id]).group_and_count(:status).all
                return { success: false, incomplete: true, error: 'annotation_store_changed' } unless current_store?(database_path: database_path)

                counts = groups.to_h { |row| [row[:status], row[:count]] }
                %w[pending assigned completed skipped].to_h { |state| [state.to_sym, counts.fetch(state, 0)] }
                                                      .merge(success: true, queue: queue_name, total: groups.sum { |row| row[:count] })
              end

              def completed_rows(queue_name:, database_path:, **)
                queue = queue_record(name: queue_name, database_path: database_path)
                return { success: false, error: 'annotation_store_unavailable' } unless current_store?(database_path: database_path)
                return { success: false, error: 'queue_not_found' } unless queue

                rows = naked.where(queue_id: queue[:id], status: 'completed').order(:id).all.map do |item|
                  item.slice(:input, :output, :label_score, :label_category, :explanation)
                end
                return { success: false, incomplete: true, error: 'annotation_store_changed' } unless current_store?(database_path: database_path)

                { success: true, queue: queue_name, rows: rows, count: rows.size }
              end
            end

            dataset_module(Legion::Data::Model::Local::Eval::AnnotationItem::Persistence)
          end
        end
      end
    end
  end
end
