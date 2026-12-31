# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../support/annotation_store'

RSpec.describe Legion::Extensions::Eval::Runners::Annotation do
  include_context 'with the selected native annotation store'
  let(:host) { Legion::Extensions::Eval::Client.new }

  describe '#create_queue' do
    it 'creates a named queue' do
      result = host.create_queue(name: 'review_queue', description: 'For review')
      expect(result[:created]).to be true
      expect(result[:name]).to eq('review_queue')
    end

    it 'returns error for duplicate name' do
      host.create_queue(name: 'dup_queue')
      result = host.create_queue(name: 'dup_queue')
      expect(result[:error]).to eq('already_exists')
    end
  end

  describe '#enqueue_items' do
    before { host.create_queue(name: 'test_queue') }

    it 'adds items to the queue' do
      items = [
        { input: 'input1', output: 'output1' },
        { input: 'input2', output: 'output2' },
        { input: 'input3', output: 'output3' }
      ]
      result = host.enqueue_items(queue_name: 'test_queue', items: items)
      expect(result[:enqueued]).to eq(3)
    end

    it 'returns error for unknown queue' do
      result = host.enqueue_items(queue_name: 'missing', items: [])
      expect(result[:error]).to eq('queue_not_found')
    end
  end

  describe '#assign_next' do
    before do
      host.create_queue(name: 'assign_queue')
      host.enqueue_items(queue_name: 'assign_queue', items: [
                           { input: 'i1', output: 'o1' },
                           { input: 'i2', output: 'o2' }
                         ])
    end

    it 'assigns pending items to an annotator' do
      result = host.assign_next(queue_name: 'assign_queue', annotator: 'alice', count: 1)
      expect(result[:assigned]).to eq(1)
      expect(result[:items].first[:assigned_to]).to eq('alice')
      expect(result[:items].first[:status]).to eq('assigned')
    end
  end

  describe '#complete_annotation' do
    before do
      host.create_queue(name: 'complete_queue')
      host.enqueue_items(queue_name: 'complete_queue', items: [{ input: 'i', output: 'o' }])
      assigned = host.assign_next(queue_name: 'complete_queue', annotator: 'bob', count: 1)
      @item_id = assigned[:items].first[:id]
    end

    it 'marks item as completed with label' do
      result = host.complete_annotation(item_id: @item_id, label_score: 0.9,
                                        label_category: 'correct', explanation: 'Good answer')
      expect(result[:completed]).to be true
    end
  end

  describe '#skip_annotation' do
    before do
      host.create_queue(name: 'skip_queue')
      host.enqueue_items(queue_name: 'skip_queue', items: [{ input: 'i', output: 'o' }])
      assigned = host.assign_next(queue_name: 'skip_queue', annotator: 'carol', count: 1)
      @item_id = assigned[:items].first[:id]
    end

    it 'marks item as skipped' do
      result = host.skip_annotation(item_id: @item_id, reason: 'ambiguous')
      expect(result[:skipped]).to be true
    end
  end

  describe '#queue_stats' do
    before do
      host.create_queue(name: 'stats_queue')
      host.enqueue_items(queue_name: 'stats_queue', items: [
                           { input: 'i1', output: 'o1' },
                           { input: 'i2', output: 'o2' },
                           { input: 'i3', output: 'o3' }
                         ])
      assigned = host.assign_next(queue_name: 'stats_queue', annotator: 'dave', count: 2)
      host.complete_annotation(item_id: assigned[:items].first[:id],
                               label_score: 0.8, label_category: 'ok', explanation: 'Fine')
    end

    it 'returns correct counts' do
      result = host.queue_stats(queue_name: 'stats_queue')
      expect(result[:total]).to eq(3)
      expect(result[:pending]).to eq(1)
      expect(result[:assigned]).to eq(1)
      expect(result[:completed]).to eq(1)
    end
  end

  describe '#export_to_dataset' do
    before do
      host.create_queue(name: 'export_queue')
      host.enqueue_items(queue_name: 'export_queue', items: [{ input: 'i1', output: 'o1' }])
      assigned = host.assign_next(queue_name: 'export_queue', annotator: 'eve', count: 1)
      host.complete_annotation(item_id: assigned[:items].first[:id],
                               label_score: 0.9, label_category: 'correct', explanation: 'Good')
    end

    it 'returns completed items as dataset rows' do
      result = host.export_to_dataset(queue_name: 'export_queue')
      expect(result[:rows].size).to eq(1)
      expect(result[:rows].first[:input]).to eq('i1')
      expect(result[:rows].first[:label_score]).to eq(0.9)
    end
  end

  it 'does not claim completion for a missing item' do
    expect(host.complete_annotation(item_id: 99, label_score: 1.0)).to include(success: false, completed: false, error: 'item_not_found')
    expect(host.skip_annotation(item_id: 99)).to include(success: false, skipped: false, error: 'item_not_found')
  end

  it 'does not reassign a previously assigned item' do
    host.create_queue(name: 'single')
    host.enqueue_items(queue_name: 'single', items: [{ input: 'item', output: 'answer' }])
    first = host.assign_next(queue_name: 'single', annotator: 'first')
    second = host.assign_next(queue_name: 'single', annotator: 'second')
    expect(first[:assigned]).to eq(1)
    expect(second).to include(success: true, assigned: 0, items: [])
  end

  it 'returns plain records through the actual named models' do
    host.create_queue(name: 'plain')
    queue = Legion::Data::Model::Local::Eval::AnnotationQueue.on.queue(name: 'plain')
    expect(queue).to be_a(Hash)
    expect(queue[:name]).to eq('plain')
  end

  it 'retains an honestly incomplete batch instead of implying rollback' do
    host.create_queue(name: 'partial')
    result = host.enqueue_items(queue_name: 'partial', items: [{ input: 'retained', output: 'answer' }, { input: nil, output: 'invalid' }])
    expect(result).to include(success: false, incomplete: true, error: 'annotation_enqueue_incomplete')
    expect(result[:item_ids].size).to eq(1)
    expect(host.queue_stats(queue_name: 'partial')).to include(total: 1, pending: 1)
  end

  it 'claims one pending item once when two native clients compete' do
    host.create_queue(name: 'competing')
    host.enqueue_items(queue_name: 'competing', items: [{ input: 'one', output: 'answer' }])
    clients = [host, Legion::Extensions::Eval::Client.new]
    results = clients.each_with_index.map do |client, index|
      Thread.new { client.assign_next(queue_name: 'competing', annotator: "reviewer-#{index}", count: 1) }
    end.map(&:value)
    expect(results).to all(include(success: true))
    expect(results.sum { |result| result[:assigned] }).to eq(1)
    expect(results.flat_map { |result| result[:items] }.map { |item| item[:id] }.uniq.size).to eq(1)
  end

  it 'does not retarget an existing client when another store is explicitly selected' do
    original = host
    original.create_queue(name: 'original')
    path = File.join(File.dirname(Legion::Data::Local.db_path), 'different.sqlite3')
    Legion::Data::Local.shutdown
    Legion::Data::Local.setup(database: path)
    Legion::Extensions::Eval::Helpers::AnnotationSchema.create_tables
    other = Legion::Extensions::Eval::Client.new
    expect(original.create_queue(name: 'must_not_move')).to include(success: false, error: 'annotation_store_unavailable')
    expect(other.queue_stats(queue_name: 'must_not_move')).to include(success: false, error: 'queue_not_found')
    expect(other.create_queue(name: 'selected')).to include(success: true, created: true)
  end
end
