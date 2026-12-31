# frozen_string_literal: true

require 'legion/data/local'
require 'legion/data/models/local'

module Legion
  module Data
    module Model
      module Local
        module Eval
          class AnnotationQueue < Legion::Data::Local.model(:annotation_queues)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            one_to_many :items, class: 'Legion::Data::Model::Local::Eval::AnnotationItem', key: :queue_id

            dataset_module do
              def current_store?(database_path:, **)
                Legion::Data::Local.connected? && Legion::Data::Local.db_path == database_path && db.equal?(Legion::Data::Local.connection)
              end

              def create_queue(name:, database_path:, **opts)
                return { success: false, error: 'annotation_store_unavailable' } unless current_store?(database_path: database_path)

                id = insert(name: name, description: opts[:description], evaluator_config: opts[:evaluator_config],
                            assignment_strategy: opts.fetch(:assignment_strategy, 'round_robin'),
                            items_per_annotator: opts.fetch(:items_per_annotator, 20), created_at: Time.now.utc)
                unless current_store?(database_path: database_path)
                  return { success: false, incomplete: true, created: true, queue_id: id, error: 'annotation_store_changed' }
                end

                { success: true, created: true, name: name, queue_id: id }
              rescue Sequel::UniqueConstraintViolation => e
                Legion::Data::Model::Local::Eval::AnnotationQueue.handle_exception(e, level: :warn, operation: :create_annotation_queue)
                { success: false, error: 'already_exists', name: name }
              end

              def queue(name:, database_path: Legion::Data::Local.db_path, **)
                return unless current_store?(database_path: database_path)

                row = naked.where(name: name).first
                row if current_store?(database_path: database_path)
              end
            end
          end
        end
      end
    end
  end
end
