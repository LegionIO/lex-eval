# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'legion/extensions/eval/helpers/comparison_store'
require 'tmpdir'

RSpec.describe Legion::Extensions::Eval::Helpers::ComparisonStore, '.read_only' do
  around do |example|
    Dir.mktmpdir('comparison-store-read-only-') do |directory|
      @directory = directory
      example.run
    end
  end

  def root
    File.join(@directory, 'comparison')
  end

  def store
    @store ||= described_class.new(root: root, bytes: 1_048_576)
  end

  def create_record
    store.write(name: 'plan.json', payload: { plan_id: 'plan-1', status: 'sealed' })
  end

  it 'reads an existing authenticated record without changing its shape' do
    written = create_record

    reader = described_class.read_only(root: root, bytes: 1_048_576)
    expect(reader.read(name: 'plan.json')).to eq(written)
    expect(Dir.children(root).sort).to eq(%w[.authentication-key plan.json])
  end

  it 'uses the configured native record bound unless the caller supplies a bound' do
    create_record
    Legion::Settings.with_overlay(extensions: { eval: { comparison: { record_bytes: 32 } } }) do
      expect { described_class.read_only(root: root).read(name: 'plan.json') }
        .to raise_error(Legion::Extensions::Eval::Helpers::CheckComparisonError) { |error|
          expect(error.reason).to eq('comparison_record_too_large')
        }
      expect(described_class.read_only(root: root, bytes: 1_048_576).read(name: 'plan.json')[:payload][:status]).to eq('sealed')
    end
  end

  it 'rejects a missing root without creating files' do
    missing = File.join(@directory, 'missing')

    expect do
      described_class.read_only(root: missing)
    end.to raise_error(Legion::Extensions::Eval::Helpers::CheckComparisonError) { |error|
      expect(error.reason).to eq('comparison_root_missing')
    }
    expect(File.exist?(missing)).to be(false)
    expect(Dir.children(@directory)).to eq([])
  end

  it 'rejects a missing authentication key without creating one' do
    FileUtils.mkdir(root, mode: 0o700)

    expect do
      described_class.read_only(root: root)
    end.to raise_error(Legion::Extensions::Eval::Helpers::CheckComparisonError) { |error|
      expect(error.reason).to eq('comparison_key_missing')
    }
    expect(Dir.children(root)).to eq([])
  end

  it 'rejects a missing named record without creating it' do
    create_record
    files_before = Dir.children(root).sort
    reader = described_class.read_only(root: root)

    expect do
      reader.read(name: 'scorecard.json')
    end.to raise_error(Legion::Extensions::Eval::Helpers::CheckComparisonError) { |error|
      expect(error.reason).to eq('comparison_record_missing')
    }
    expect(Dir.children(root).sort).to eq(files_before)
  end

  it 'rejects a tampered payload or authentication envelope' do
    create_record
    path = File.join(root, 'plan.json')
    File.chmod(0o600, path)
    envelope = Legion::JSON.load(File.binread(path))
    envelope[:payload][:status] = 'tampered'
    File.binwrite(path, Legion::JSON.dump(envelope))
    File.chmod(0o400, path)

    reader = described_class.read_only(root: root)
    expect do
      reader.read(name: 'plan.json')
    end.to raise_error(Legion::Extensions::Eval::Helpers::CheckComparisonError) { |error|
      expect(error.reason).to eq('invalid_native_record')
    }
  end
end
