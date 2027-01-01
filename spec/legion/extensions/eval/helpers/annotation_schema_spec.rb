# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../support/annotation_store'

RSpec.describe Legion::Extensions::Eval::Helpers::AnnotationSchema do
  include_context 'with the selected native annotation store'

  describe '.create_tables' do
    it 'creates annotation_queues table' do
      expect(Legion::Data::Model::Local::Eval::AnnotationQueue.table_name).to eq(:annotation_queues)
    end

    it 'creates annotation_items table' do
      expect(Legion::Data::Model::Local::Eval::AnnotationItem.table_name).to eq(:annotation_items)
    end

    it 'is idempotent' do
      Legion::Extensions::Eval::Client.new.create_queue(name: 'retained')
      expect(described_class.create_tables).to eq(success: true)
      expect(Legion::Data::Model::Local::Eval::AnnotationQueue.on.queue(name: 'retained')).to include(name: 'retained')
    end

    it 'creates annotation_queues with expected columns' do
      columns = Legion::Data::Model::Local::Eval::AnnotationQueue.columns
      expect(columns).to include(:id, :name, :description, :assignment_strategy, :items_per_annotator, :created_at)
    end

    it 'creates annotation_items with expected columns' do
      columns = Legion::Data::Model::Local::Eval::AnnotationItem.columns
      expect(columns).to include(:id, :queue_id, :input, :output, :status, :assigned_to, :label_score)
    end

    it 'refuses an injected database rather than retargeting the active store' do
      path = Legion::Data::Local.db_path
      expect { described_class.create_tables(Object.new) }.to raise_error(ArgumentError, /original store/)
      expect { Legion::Extensions::Eval::Client.new(db: Object.new) }.to raise_error(ArgumentError, /original annotation database/)
      expect(Legion::Data::Local.db_path).to eq(path)
    end
  end
end
