# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/runners/behavior'
require 'open3'
require 'tmpdir'

RSpec.describe Legion::Extensions::Eval::Runners::Behavior, 'native material custody' do
  it 'uses genuine selected custody for success, replay and interruption, or reports its absence' do
    available = Gem.loaded_specs['lex-developer'] && Gem.loaded_specs['lex-developer'].version >= Gem::Version.new('0.1.8')
    selected = File.join(Gem.loaded_specs.fetch('lex-eval').full_gem_path, '.ci-dependencies', 'lex-developer')
    expect(available).to be_truthy if File.symlink?(selected) || File.directory?(selected)
    unless available
      Legion::Settings.with_overlay(extensions: { eval: { runners: { behavior: { enabled: true } } } }) do
        expect(described_class.freeze_checks(scope_ref: 'scope-1', operation_id: 'freeze-1', input_ref: 'input-1', input_digest: 'a' * 64)).to include(
          success: false, reason: :developer_custody_unavailable
        )
      end
      next
    end

    fixture = File.expand_path('../../../../fixtures/native_behavior_material.rb', __dir__)
    Dir.mktmpdir('native-eval-material-') do |directory|
      %w[clean lost_ack lost_completion held_next false_independence tampered_control].each do |scenario|
        database = File.join(directory, "#{scenario}.sqlite3")
        environment = { 'LEGION_MODE' => 'infra', 'LEGION_DNS_BOOTSTRAP' => 'false' }
        output, error, status = Open3.capture3(environment, RbConfig.ruby, fixture, database, scenario)
        expect(status.success?).to be(true), error
        expect(output).to include('native-eval-material-replay-passed')
      end
    end
  end
end
