# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/runners/behavior'
require 'legion/extensions/eval/actors/behavior'

RSpec.describe Legion::Extensions::Eval::Runners::Behavior do
  it 'registers exactly the two declared operations without exposing its route hook' do
    builder = Object.new.extend(Legion::Extensions::Builder::Runners)
    builder.instance_variable_set(:@runners, { behavior: { class_methods: {} } })
    builder.populate_runner_methods(:behavior, described_class)
    operations = builder.runners[:behavior][:class_methods]
    expect(operations.keys.sort).to eq(%i[freeze_checks grade])
    operations.each do |name, operation|
      expect(operation[:args].map { |kind, name| kind == :keyrest ? [:keyrest] : [kind, name] }).to eq(
        [%i[keyreq scope_ref], %i[keyreq operation_id], %i[keyreq input_ref], %i[keyreq input_digest], [:keyrest]]
      )
      definition = described_class.definition_for(name)
      expect(definition).to include(remote_invocable: true, mcp_exposed: false, idempotent: true)
      expect(definition[:inputs].keys).to eq(%i[scope_ref operation_id input_ref input_digest])
      expect(definition[:outputs].keys).to include(*Legion::Extensions::Eval::Helpers::BehaviorReceiver::NEXT_ASSIGNMENT_COMMITMENTS)
    end
    expect(described_class.skip_routes).to eq(%i[freeze_checks grade])
  end

  it 'defaults the literal native subscription to enabled evaluation admission' do
    actor = Legion::Extensions::Eval::Actor::Behavior
    expect(actor.superclass).to eq(Legion::Extensions::Actors::Subscription)
    expect(actor.public_instance_methods(false)).not_to include(:runner_class, :function, :runner_function)
    defaults = Legion::Extensions::Eval.default_settings
    expect(defaults[:enabled]).to be(true)
    expect(defaults[:runners][:behavior][:enabled]).to be(true)
    expect(defaults[:canary][:enabled]).to be(true)
    expect(Legion::Extensions::Eval.online_default_settings[:enabled]).to be(true)
    expect(Legion::Extensions::Eval.remote_invocable?).to be(false)
  end

  it 'honors an explicit false Behavior override' do
    Legion::Settings.with_overlay(extensions: { eval: { runners: { behavior: { enabled: false } } } }) do
      expect(described_class.grade(scope_ref: 'scope-one', operation_id: 'grade-one', input_ref: 'input-one', input_digest: 'a' * 64)).to include(
        success: false, status: 'task.failed', outcome: 'declined', reason: :behavior_disabled
      )
    end
  end

  it 'reports unavailable optional custody without another store or execution path' do
    hide_const('Legion::Extensions::Developer')
    allow(Gem).to receive(:loaded_specs).and_return(Gem.loaded_specs.except('lex-developer'))
    Legion::Settings.with_overlay(extensions: { eval: { runners: { behavior: { enabled: true } } } }) do
      expect(described_class.grade(scope_ref: 'scope-one', operation_id: 'grade-one', input_ref: 'input-one', input_digest: 'a' * 64)).to include(
        success: false, status: 'task.failed', outcome: 'declined', reason: :developer_custody_unavailable
      )
    end
  end
end
