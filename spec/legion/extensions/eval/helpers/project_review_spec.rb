# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'

RSpec.describe Legion::Extensions::Eval::Client, 'trusted project review' do
  let(:report) do
    { success: true,
      rspec:   { success: true, exit_code: 0, parsed: { examples: 2, failures: 0, pending: 0, errors_outside_of_examples: 0, passed: true } },
      rubocop: { success: true, exit_code: 0, parsed: { files: 3, offenses: 0, clean: true } } }
  end
  let(:reviewer) { Legion::Extensions::Eval::Runners::AgenticReview }

  around do |example|
    Dir.mktmpdir('project-review-spec-') do |directory|
      @directory = directory
      FileUtils.mkdir_p(File.join(directory, 'lib'))
      FileUtils.mkdir_p(File.join(directory, 'spec', 'nested'))
      { 'Gemfile' => "source 'https://rubygems.org'\n", 'Gemfile.lock' => 'locked',
        '.rspec' => '--require spec_helper', '.rubocop.yml' => 'AllCops: {}',
        'lib/a.rb' => 'module A; def self.value = 1; end', 'lib/b.rb' => 'module B; def self.value = A.value; end',
        'spec/spec_helper.rb' => "require_relative '../lib/a'", 'spec/nested/a_spec.rb' => '# trusted project specs' }.each do |path, bytes|
        File.write(File.join(directory, path), bytes)
      end
      policy = { run_specs: true, llm_review: true, quality_gate: { enabled: false } }
      Legion::Settings.with_overlay(codegen: { self_generate: { validation: policy } }) { example.run }
    end
  end

  before do
    exec = Module.new
    exec.define_singleton_method(:settings) { { enabled: true } }
    exec.define_singleton_method(:remote_invocable?) { false }
    exec.define_singleton_method(:mcp_tools?) { false }
    stub_const('Legion::Extensions::Exec', exec)
    stub_const('Legion::Extensions::Exec::Runners', Module.new)
    stub_const('Legion::Extensions::Exec::Runners::Bundler', Module.new)
    Legion::Extensions::Exec::Runners::Bundler.define_singleton_method(:verify_project) { |**| {} }
    allow(Legion::Extensions::Exec::Runners::Bundler).to receive(:verify_project).and_return(report)
    allow(reviewer).to receive(:review_output).and_return(recommendation: 'approve', confidence: 1.0, issues: [])
  end

  def review(sources: { 'lib/a.rb' => 'module A; def self.value = 2; end' }, **)
    described_class.new(project_roots: [@directory]).review_project(path: @directory, sources: sources)
  end

  it 'tests a complete overlay with original spec paths and never writes the approved project' do
    allow(Legion::Extensions::Exec::Runners::Bundler).to receive(:verify_project) do |path:|
      expect(path).not_to eq(@directory)
      expect(File.read(File.join(path, 'lib/a.rb'))).to include('= 2')
      expect(File.read(File.join(path, 'lib/b.rb'))).to include('= 3')
      expect(File.read(File.join(path, 'spec/spec_helper.rb'))).to eq("require_relative '../lib/a'")
      expect(File.read(File.join(path, '.rspec'))).to eq('--require spec_helper')
      report
    end
    sources = { 'lib/a.rb' => 'module A; def self.value = 2; end', 'lib/b.rb' => 'module B; def self.value = 3; end' }
    result = review(sources: sources)
    expect(result).to include(success: true, verdict: 'approve')
    expect(result[:files_sha256].size).to eq(2)
    expect(result[:input_pins].keys).to include('Gemfile', 'Gemfile.lock', '.rspec', 'spec/spec_helper.rb', 'spec/nested/a_spec.rb')
    expect(File.read(File.join(@directory, 'lib/a.rb'))).to include('= 1')
    result[:reviews].each_value { |item| expect(item.keys & %i[code spec_code]).to eq([]) }
    expect(Legion::Extensions::Exec::Runners::Bundler).to have_received(:verify_project).once
    expect(reviewer).to have_received(:review_output).twice
  end

  it 'checks all supplied changes before any project execution' do
    result = review(sources: { 'lib/a.rb' => 'module A; end', 'lib/b.rb' => 'def broken(' })
    expect(result).to include(success: false, reason: :source_preflight_failed)
    expect(Legion::Extensions::Exec::Runners::Bundler).not_to have_received(:verify_project)
    expect(reviewer).not_to have_received(:review_output)
  end

  [true, false].product([true, false]).each do |remote, mcp|
    it "permits an authorized local review with remote invocation #{remote} and MCP #{mcp}" do
      allow(Legion::Extensions::Exec).to receive(:remote_invocable?).and_return(remote)
      allow(Legion::Extensions::Exec).to receive(:mcp_tools?).and_return(mcp)

      expect(review).to include(success: true, verdict: 'approve')
      expect(Legion::Extensions::Exec::Runners::Bundler).to have_received(:verify_project).once
    end
  end

  it 'retains an operation-specific refusal when fleet exposure is enabled' do
    allow(Legion::Extensions::Exec).to receive(:remote_invocable?).and_return(true)
    allow(Legion::Extensions::Exec).to receive(:mcp_tools?).and_return(true)
    allow(Legion::Extensions::Exec::Runners::Bundler).to receive(:verify_project).and_return(success: false, error: :unauthorized)

    expect(review).to include(success: false, reason: :project_verification_failed)
    expect(reviewer).not_to have_received(:review_output)
  end

  it 'requires Exec to be enabled independently of fleet exposure' do
    allow(Legion::Extensions::Exec).to receive(:settings).and_return(enabled: false)

    expect(review).to include(success: false, reason: :local_exec_unavailable)
    expect(Legion::Extensions::Exec::Runners::Bundler).not_to have_received(:verify_project)
    expect(reviewer).not_to have_received(:review_output)
  end

  it 'keeps failed native project checks and makes no reviewer call' do
    report[:success] = false
    report[:rspec][:success] = false
    expect(review).to include(success: false, reason: :project_verification_failed)
    expect(reviewer).not_to have_received(:review_output)
  end

  it 'preserves empty trusted project fixtures in the pinned snapshot' do
    File.write(File.join(@directory, 'spec/empty.txt'), '')
    result = review
    expect(result).to include(success: true)
    expect(result[:input_pins]['spec/empty.txt']).to eq(Digest::SHA256.hexdigest(''))
  end

  it 'preserves ordinary rejection after passing project checks' do
    allow(reviewer).to receive(:review_output).and_return(recommendation: 'reject', confidence: 1.0, issues: ['rejected'])
    expect(review).to include(success: false, verdict: 'reject', reason: :review_not_approved)
  end

  it 'requires operation scope and ignores caller trust flags' do
    client = described_class.new
    expect(client.review_project(path: @directory, sources: {}, trusted_specs: true,
                                 project_roots: [@directory])).to include(success: false, reason: :invalid_project)
    client = described_class.new(trusted_specs: true)
    expect(client.review_project(path: @directory, sources: { 'lib/a.rb' => 'module A; end' })).to include(success: false, reason: :invalid_project)
    expect(Legion::Extensions::Exec::Runners::Bundler).not_to have_received(:verify_project)
  end

  it 'refuses unscoped and nonlocal project paths with both exposure surfaces enabled' do
    allow(Legion::Extensions::Exec).to receive(:remote_invocable?).and_return(true)
    allow(Legion::Extensions::Exec).to receive(:mcp_tools?).and_return(true)
    client = described_class.new(project_roots: [@directory], trusted_specs: true)
    expect(client.review_project(path: 'https://example.invalid/project', sources: {})).to include(success: false, reason: :invalid_project)
    expect(client.review_project(path: File.dirname(@directory), sources: {})).to include(success: false, reason: :invalid_project)
    expect(Legion::Extensions::Exec::Runners::Bundler).not_to have_received(:verify_project)
    expect(reviewer).not_to have_received(:review_output)
  end

  it 'rejects a changed input project before publishing approval' do
    allow(reviewer).to receive(:review_output) do
      File.write(File.join(@directory, '.rspec'), '# changed by another writer')
      { recommendation: 'approve', confidence: 1.0, issues: [] }
    end
    expect(review).to include(success: false, reason: :stale_project)
  end

  it 'rejects mutated staged files even when a verifier reports success' do
    allow(Legion::Extensions::Exec::Runners::Bundler).to receive(:verify_project) do |path:|
      File.chmod(0o600, File.join(path, 'lib/a.rb'))
      File.write(File.join(path, 'lib/a.rb'), 'module Replaced; end')
      report
    end
    expect(review).to include(success: false, reason: :stale_project)
    expect(reviewer).not_to have_received(:review_output)
  end

  it 'refuses zero-test or malformed native results rather than treating success as evidence' do
    report[:rspec][:parsed][:examples] = 0
    expect(review).to include(success: false, reason: :review_not_approved)
    expect(reviewer).not_to have_received(:review_output)
  end

  it 'refuses links, private environment files and candidate changes outside library targets' do
    File.symlink('a.rb', File.join(@directory, 'lib/link.rb'))
    expect(review).to include(success: false, reason: :invalid_project)
    File.unlink(File.join(@directory, 'lib/link.rb'))
    File.write(File.join(@directory, '.env'), 'private fixture')
    expect(review).to include(success: false, reason: :invalid_project)
    File.unlink(File.join(@directory, '.env'))
    expect(review(sources: { 'spec/nested/a_spec.rb' => '# altered test' })).to include(success: false, reason: :invalid_project)
    expect(Legion::Extensions::Exec::Runners::Bundler).not_to have_received(:verify_project)
  end

  it 'does not expose the project proof path as a public review payload override' do
    expect(described_class.new.respond_to?(:perform_code_review)).to be(false)
    expect(described_class.new.respond_to?(:review_project_file)).to be(false)
  end
end
