# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Eval native runner registration' do
  {
    Legion::Extensions::Eval::Runners::Evaluation    => %i[list_evaluators run_evaluation],
    Legion::Extensions::Eval::Runners::Annotation    => %i[assign_next complete_annotation create_queue enqueue_items export_to_dataset queue_stats
                                                           skip_annotation],
    Legion::Extensions::Eval::Runners::AgenticReview => %i[review_experiment review_output review_with_escalation],
    Legion::Extensions::Eval::Runners::CodeReview    => %i[evaluate_behavior review_generated],
    Legion::Extensions::Eval::Runners::Online        => %i[evaluate_response]
  }.each do |runner, functions|
    it "registers only the intended functions on #{runner}" do
      builder = Object.new.extend(Legion::Extensions::Builder::Runners)
      builder.instance_variable_set(:@runners, { selected: { class_methods: {} } })
      builder.populate_runner_methods(:selected, runner)
      expect(builder.runners[:selected][:class_methods].keys.sort).to eq(functions.sort)
      expect(runner.public_instance_methods(false).sort).to eq(functions.sort)
      expect(runner.private_instance_methods(false)).to be_empty
    end
  end
end
