# frozen_string_literal: true

module Legion
  module Extensions
    module Eval
      module Runners
        module Annotation
          extend self

          include Legion::Logging::Helper

          def create_queue(name:, **opts)
            unless Legion::Extensions::Eval::Helpers::AnnotationSchema.ready? && Legion::Data::Local.db_path == @annotation_database
              return { success: false, error: 'annotation_store_unavailable' }
            end

            result = Legion::Data::Model::Local::Eval::AnnotationQueue.on.create_queue(name:          name, **opts.except(:database_path),
                                                                                       database_path: @annotation_database)
            log.info "operation=create_annotation_queue created=#{result[:created] == true}"
            result
          end

          def enqueue_items(queue_name:, items:, **)
            unless Legion::Extensions::Eval::Helpers::AnnotationSchema.ready? && Legion::Data::Local.db_path == @annotation_database
              return { success: false, error: 'annotation_store_unavailable' }
            end

            result = Legion::Data::Model::Local::Eval::AnnotationItem.on.enqueue(queue_name: queue_name, items: items, database_path: @annotation_database)
            log.info "operation=enqueue_annotations success=#{result[:success]} count=#{result[:enqueued]}"
            result
          end

          def assign_next(queue_name:, annotator:, count: 1, **)
            unless Legion::Extensions::Eval::Helpers::AnnotationSchema.ready? && Legion::Data::Local.db_path == @annotation_database
              return { success: false, error: 'annotation_store_unavailable' }
            end

            result = Legion::Data::Model::Local::Eval::AnnotationItem.on.assign_pending(
              queue_name: queue_name, annotator: annotator, count: count, database_path: @annotation_database
            )
            log.info "operation=assign_annotations success=#{result[:success]} count=#{result[:assigned]}"
            result
          end

          def complete_annotation(item_id:, label_score:, label_category: nil, explanation: nil, **)
            unless Legion::Extensions::Eval::Helpers::AnnotationSchema.ready? && Legion::Data::Local.db_path == @annotation_database
              return { success: false, error: 'annotation_store_unavailable' }
            end

            result = Legion::Data::Model::Local::Eval::AnnotationItem.on.complete(
              item_id: item_id, label_score: label_score, label_category: label_category, explanation: explanation, database_path: @annotation_database
            )
            log.info "operation=complete_annotation item_id=#{item_id} success=#{result[:success]}"
            result
          end

          def skip_annotation(item_id:, reason: nil, **)
            unless Legion::Extensions::Eval::Helpers::AnnotationSchema.ready? && Legion::Data::Local.db_path == @annotation_database
              return { success: false, error: 'annotation_store_unavailable' }
            end

            result = Legion::Data::Model::Local::Eval::AnnotationItem.on.skip(item_id: item_id, reason: reason, database_path: @annotation_database)
            log.info "operation=skip_annotation item_id=#{item_id} success=#{result[:success]}"
            result
          end

          def queue_stats(queue_name:, **)
            unless Legion::Extensions::Eval::Helpers::AnnotationSchema.ready? && Legion::Data::Local.db_path == @annotation_database
              return { success: false, error: 'annotation_store_unavailable' }
            end

            log.debug 'operation=annotation_queue_stats status=received'
            Legion::Data::Model::Local::Eval::AnnotationItem.on.counts(queue_name: queue_name, database_path: @annotation_database)
          end

          def export_to_dataset(queue_name:, **)
            unless Legion::Extensions::Eval::Helpers::AnnotationSchema.ready? && Legion::Data::Local.db_path == @annotation_database
              return { success: false, error: 'annotation_store_unavailable' }
            end

            log.debug 'operation=export_annotations status=received'
            Legion::Data::Model::Local::Eval::AnnotationItem.on.completed_rows(queue_name: queue_name, database_path: @annotation_database)
          end
        end
      end
    end
  end
end
