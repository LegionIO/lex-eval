# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Eval::Actor::CodeReviewSubscriber do
  it 'uses the real native subscription while the parent keeps its local policy' do
    expect(described_class.superclass).to eq(Legion::Extensions::Actors::Subscription)
    expect(Legion::Extensions::Eval.remote_invocable?).to be(false)
  end
end
