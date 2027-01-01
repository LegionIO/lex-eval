# frozen_string_literal: true

require 'legion/data/helper'

module Legion
  module Extensions
    module Eval
      module Helpers
        module AnnotationSchema
          extend Legion::Logging::Helper
          extend Legion::Data::Helper

          # Setup is explicit. Loading Eval neither selects a database nor
          # registers migrations on an unrelated active local store.
          def self.create_tables(*databases, **opts)
            if databases.any? || opts.key?(:db) || opts.key?(:database)
              raise ArgumentError, 'Select the original store through Legion::Data::Local.setup(database: path) before annotation setup'
            end

            require 'legion/data/local'

            raise ArgumentError, 'Select an annotation store through Legion::Data::Local.setup first' unless local_data_connected?

            database_path = Legion::Data::Local.db_path
            path = File.expand_path('../data/local_migrations', __dir__)
            Legion::Data::Local.register_migrations(name: :eval_annotations, path: path)
            raise ArgumentError, 'Annotation store changed during setup' unless Legion::Data::Local.db_path == database_path

            require 'legion/data/models/local/eval/annotation_queue'
            require 'legion/data/models/local/eval/annotation_item'
            Legion::Data::Model::Local::Eval::AnnotationQueue.on.columns
            Legion::Data::Model::Local::Eval::AnnotationItem.on.columns
            raise ArgumentError, 'Annotation store changed during setup' unless Legion::Data::Local.db_path == database_path

            log.info 'operation=annotation_setup status=ready'
            { success: true }
          end

          def self.ready?(**)
            return false unless defined?(Legion::Data::Local)
            return false unless Legion::Data::Local.registered_migrations[:eval_annotations] == File.expand_path('../data/local_migrations', __dir__)
            return false unless local_data_connected?

            Legion::Data::Model::Local.const_defined?(:Eval, false) &&
              Legion::Data::Model::Local::Eval.const_defined?(:AnnotationQueue, false) &&
              Legion::Data::Model::Local::Eval.const_defined?(:AnnotationItem, false)
          end
        end
      end
    end
  end
end
