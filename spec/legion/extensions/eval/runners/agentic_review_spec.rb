# frozen_string_literal: true

require 'spec_helper'
require 'support/structured_review'

RSpec.describe Legion::Extensions::Eval::Runners::AgenticReview do
  let(:host) { Object.new.extend(described_class) }

  include_context 'with a structured reviewer'

  let(:review_result) do
    { confidence: 0.92, recommendation: 'approve',
      issues: [], explanation: 'Output is well-structured.' }
  end

  describe '#review_output' do
    before { allow(Legion::LLM).to receive(:structured).and_return({ data: review_result, valid: true }) }

    it 'returns review with confidence and recommendation' do
      result = host.review_output(input: 'question', output: 'answer')
      expect(result[:confidence]).to eq(0.92)
      expect(result[:recommendation]).to eq('approve')
    end

    it 'supports the module receiver used by CodeReview and emits one dispatch marker' do
      logger = spy('logger')
      allow_any_instance_of(Legion::Extensions::Eval::Helpers::AgenticReview).to receive(:log).and_return(logger)
      expect(described_class.review_output(input: 'query', output: 'answer')).to eq(review_result)
      expect(logger).to have_received(:unknown).once.with(a_string_including('action=llm_call', 'source=lex-eval', 'operation=agentic_review',
                                                                             'api=structured'))
      expect(Legion::LLM).to have_received(:structured).once.with(
        hash_including(tools: [], tool_choice: { mode: :none }, debate: false,
                       caller: a_hash_including(extension: 'lex-eval', requested_by: a_hash_including(type: :service)),
                       messages: [a_hash_including(content: a_string_including('query', 'answer'))])
      )
    end

    it 'keeps the original error visible when the caller uses an incompatible signature' do
      allow(Legion::LLM).to receive(:structured).and_raise(ArgumentError, 'missing messages')
      expect { host.review_output(input: 'q', output: 'a') }.to raise_error(ArgumentError, 'missing messages')
    end

    it 'rejects an invalid recommendation or confidence even when the JSON parsed' do
      [review_result.merge(recommendation: 'unknown'), review_result.merge(confidence: '0.95'),
       review_result.merge(confidence: 2), review_result.except(:explanation)].each do |data|
        allow(Legion::LLM).to receive(:structured).and_return({ data: data, valid: true })
        expect(host.review_output(input: 'q', output: 'a')).to include(recommendation: 'reject', confidence: 0.0, error: 'invalid review fields')
      end
    end

    it 'uses custom review prompt when provided' do
      host.review_output(input: 'q', output: 'a', review_prompt: 'Be strict.')
      expect(Legion::LLM).to have_received(:structured).with(
        hash_including(messages: [hash_including(role: 'user', content: include('Be strict.'))])
      )
    end
    it 'returns the review when structured output has string keys' do
      allow(Legion::LLM).to receive(:structured).and_return(
        { data:  { 'confidence' => 0.8, 'recommendation' => 'approve', 'issues' => [], 'explanation' => 'ok' },
          valid: true }
      )
      result = host.review_output(input: 'q', output: 'a')
      expect(result[:confidence]).to eq(0.8)
      expect(result[:recommendation]).to eq('approve')
    end

    it 'rejects when structured output is invalid' do
      allow(Legion::LLM).to receive(:structured).and_return({ data: nil, valid: false, error: 'JSON parse failed' })
      result = host.review_output(input: 'q', output: 'a')
      expect(result[:confidence]).to eq(0.0)
      expect(result[:recommendation]).to eq('reject')
      expect(result[:explanation]).to include('JSON parse failed')
    end
    it 'refuses unsupported guarantees before checking the service or making any model request' do
      hide_const('Legion::LLM::Helper')
      expect(Legion::LLM).not_to receive(:started?)
      [{ instance: 'review-instance' }, { maximum_attempts: 1 }, { instance: 'review-instance', include_metadata: true },
       { maximum_attempts: 1, include_metadata: true }].each do |controls|
        result = host.review_output(input: 'question', output: 'answer', **controls)
        expect(result).to include(status: :unsupported, recommendation: 'reject', confidence: 0.0, error: 'native_review_controls_unsupported')
        expect(result.keys).not_to include(:instance, :maximum_attempts, :metadata)
      end
      expect(Legion::LLM).not_to have_received(:structured)
    end

    it 'preserves ordinary native grading and any metadata the producer actually returns' do
      metadata = { request_id: 'req-local', routing: { provider: :vllm, model: 'reviewer' } }
      data = review_result.merge(instance: 'model-claimed-instance', maximum_attempts: 1, status: 'observed', metadata: { request_id: 'forged' })
      allow(Legion::LLM).to receive(:structured).and_return({ data: data, valid: true, metadata: metadata })
      result = host.review_output(input: 'question', output: 'answer', provider: :vllm, model: 'reviewer', max_tokens: 2048, include_metadata: true)

      expect(result).to eq(review_result.merge(metadata: metadata))
      expect(Legion::LLM).to have_received(:structured).once.with(hash_including(provider: :vllm, model: 'reviewer', max_tokens: 2048, include_metadata: true))
    end
    it 'keeps metadata-only grading ordinary when an older native producer omits the optional receipt' do
      result = host.review_output(input: 'question', output: 'answer', include_metadata: true)
      expect(result).to eq(review_result)
      expect(Legion::LLM).to have_received(:structured).once.with(hash_including(include_metadata: true))
    end

    it 'preserves native terminal metadata on invalid structured output' do
      metadata = { request_id: 'req-failed', routing: { provider: :vllm, model: 'reviewer' } }
      allow(Legion::LLM).to receive(:structured).and_return(
        { data: { metadata: { request_id: 'forged' } }, valid: false, error: 'JSON parse failed', metadata: metadata }
      )

      result = host.review_output(input: 'question', output: 'answer')

      expect(result).to include(recommendation: 'reject', error: a_string_including('JSON parse failed'), metadata: metadata)
    end
  end

  describe '#review_with_escalation' do
    it 'preserves an unsupported control instead of dropping it or escalating another review' do
      hide_const('Legion::LLM::Helper')
      expect(Legion::LLM).not_to receive(:structured)
      result = host.review_with_escalation(input: 'q', output: 'a', instance: 'review-instance', include_metadata: true)
      expect(result).to include(status: :unsupported, recommendation: 'reject')
      expect(result.keys).not_to include(:action, :escalated)
    end

    it 'forwards an ordinary metadata-only request and preserves the actual receipt' do
      metadata = { request_id: 'req-review' }
      allow(Legion::LLM).to receive(:structured).and_return({ valid: true, data: review_result, metadata: metadata })
      result = host.review_with_escalation(input: 'q', output: 'a', include_metadata: true)
      expect(result).to include(review_result.merge(metadata: metadata, action: :auto_approve, escalated: false))
      expect(Legion::LLM).to have_received(:structured).once.with(hash_including(include_metadata: true))
    end

    it 'escalates confident rejections and requests for revision' do
      %w[reject revise].each do |recommendation|
        allow(Legion::LLM).to receive(:structured).and_return(
          { data: { confidence: 0.99, recommendation: recommendation, explanation: 'Fails the review.' }, valid: true }
        )
        result = host.review_with_escalation(input: 'q', output: 'a')
        expect(result).to include(recommendation: recommendation, escalated: true)
        expect(result[:action]).not_to eq(:auto_approve)
      end
    end

    context 'high confidence (> 0.9)' do
      before do
        allow(Legion::LLM).to receive(:structured).and_return(
          { data: { confidence: 0.95, recommendation: 'approve', issues: [], explanation: 'Good.' }, valid: true }
        )
      end

      it 'auto-approves' do
        result = host.review_with_escalation(input: 'q', output: 'a')
        expect(result[:action]).to eq(:auto_approve)
        expect(result[:escalated]).to be false
      end
    end

    context 'medium confidence (0.6-0.9)' do
      before do
        allow(Legion::LLM).to receive(:structured).and_return(
          { data: { confidence: 0.75, recommendation: 'revise',
            issues: [{ severity: 'minor', description: 'typo' }], explanation: 'Mostly fine.' }, valid: true }
        )
      end

      it 'escalates to light review' do
        result = host.review_with_escalation(input: 'q', output: 'a')
        expect(result[:action]).to eq(:light_review)
        expect(result[:escalated]).to be true
        expect(result[:priority]).to eq(:low)
      end
    end

    context 'low confidence (< 0.6)' do
      before do
        allow(Legion::LLM).to receive(:structured).and_return(
          { data: { confidence: 0.3, recommendation: 'reject',
            issues: [{ severity: 'critical', description: 'wrong' }], explanation: 'Bad.' }, valid: true }
        )
      end

      it 'escalates to full review' do
        result = host.review_with_escalation(input: 'q', output: 'a')
        expect(result[:action]).to eq(:full_review)
        expect(result[:escalated]).to be true
        expect(result[:priority]).to eq(:high)
      end
    end
  end

  describe '#review_experiment' do
    it 'keeps a restricted attempt unsupported without comparing or dispatching either output' do
      hide_const('Legion::LLM::Helper')
      expect(Legion::LLM).not_to receive(:structured)
      result = host.review_experiment(input: 'q', output_a: 'a', output_b: 'b', maximum_attempts: 1, include_metadata: true)
      expect(result).to include(reviewed: false, status: :unsupported, reason: a_string_including('native_review_controls_unsupported'))
      expect(result).not_to have_key(:winner)
    end

    it 'preserves both ordinary metadata-only review receipts' do
      first = { request_id: 'req-first' }
      second = { request_id: 'req-second' }
      allow(Legion::LLM).to receive(:structured).and_return(
        { valid: true, data: review_result, metadata: first }, { valid: true, data: review_result, metadata: second }
      )
      result = host.review_experiment(input: 'q', output_a: 'a', output_b: 'b', include_metadata: true)
      expect(result).to include(reviewed: true, winner: :tie)
      expect(result[:review_a][:metadata]).to eq(first)
      expect(result[:review_b][:metadata]).to eq(second)
      expect(Legion::LLM).to have_received(:structured).twice.with(hash_including(include_metadata: true))
    end

    # The two reviewers agreed on which retrieval log was truthful.
    # The first gave both verdicts the same confidence. The second was
    # slightly more confident in the rejection than in the approval.
    [[0.95, 0.95], [0.99, 0.98]].each do |negative, positive|
      it "chooses the accurate retrieval log with confidences #{negative} and #{positive}" do
        rejected = { recommendation: 'reject', confidence: negative, explanation: 'Missing the failure reason.' }
        approved = { recommendation: 'approve', confidence: positive, explanation: 'The reason matches the result.' }
        allow(Legion::LLM).to receive(:structured).and_return({ valid: true, data: rejected }, { valid: true, data: approved })

        result = host.review_experiment(input:    'An ambiguous filename prevented retrieval.',
                                        output_a: 'status=completed chunks=0',
                                        output_b: 'status=failed chunks=0 reason=ambiguous_source_label')

        expect(result).to include(reviewed: true, winner: :b, delta: (negative - positive).round(3))
      end
    end

    [
      ['reject', 0.99, 'approve', 0.82, :b],
      ['approve', 0.82, 'reject', 0.99, :a],
      ['revise', 0.98, 'approve', 0.97, :b],
      ['reject', 0.97, 'revise', 0.81, :b],
      ['reject', 0.96, 'reject', 0.70, :tie],
      ['revise', 0.61, 'revise', 0.88, :tie],
      ['approve', 0.76, 'approve', 0.91, :b]
    ].each do |a, ca, b, cb, winner|
      it "compares #{a} at #{ca} with #{b} at #{cb} without treating confidence as approval" do
        first = { recommendation: a, confidence: ca, explanation: 'First review' }
        second = { recommendation: b, confidence: cb, explanation: 'Second review' }
        allow(Legion::LLM).to receive(:structured).and_return({ valid: true, data: first }, { valid: true, data: second })
        result = host.review_experiment(input: 'q', output_a: 'a', output_b: 'b', provider: 'vllm', model: 'model-a')
        expect(result).to include(reviewed: true, winner: winner, delta: (ca - cb).round(3), review_a: first, review_b: second)
        expect(Legion::LLM).to have_received(:structured).twice.with(
          hash_including(model: 'model-a', provider: 'vllm', tools: [], tool_choice: { mode: :none }, debate: false)
        )
      end
    end

    it 'does not report two missing reviews as a tie' do
      allow(Legion::LLM).to receive(:started?).and_return(false)
      result = host.review_experiment(input: 'q', output_a: 'first', output_b: 'second')
      expect(result).to include(reviewed: false, reason: a_string_including('LLM unavailable'))
      expect(result).not_to have_key(:winner)
    end

    context 'when output_a scores higher' do
      before do
        call_count = 0
        allow(Legion::LLM).to receive(:structured) do
          call_count += 1
          if call_count == 1
            { data: { confidence: 0.9, recommendation: 'approve', issues: [], explanation: 'Excellent.' }, valid: true }
          else
            { data: { confidence: 0.6, recommendation: 'revise', issues: [], explanation: 'Decent.' }, valid: true }
          end
        end
      end

      it 'declares output_a as winner' do
        result = host.review_experiment(input: 'q', output_a: 'good answer', output_b: 'ok answer')
        expect(result[:winner]).to eq(:a)
        expect(result[:reviewed]).to be true
      end

      it 'calculates positive delta' do
        result = host.review_experiment(input: 'q', output_a: 'good', output_b: 'ok')
        expect(result[:delta]).to eq(0.3)
      end
    end

    context 'when output_b scores higher' do
      before do
        call_count = 0
        allow(Legion::LLM).to receive(:structured) do
          call_count += 1
          if call_count == 1
            { data: { confidence: 0.5, recommendation: 'revise', issues: [], explanation: 'Weak.' }, valid: true }
          else
            { data: { confidence: 0.85, recommendation: 'approve', issues: [], explanation: 'Strong.' }, valid: true }
          end
        end
      end

      it 'declares output_b as winner' do
        result = host.review_experiment(input: 'q', output_a: 'weak', output_b: 'strong')
        expect(result[:winner]).to eq(:b)
        expect(result[:reviewed]).to be true
      end

      it 'calculates negative delta' do
        result = host.review_experiment(input: 'q', output_a: 'weak', output_b: 'strong')
        expect(result[:delta]).to eq(-0.35)
      end
    end

    context 'when scores are within 0.05 of each other' do
      before do
        call_count = 0
        allow(Legion::LLM).to receive(:structured) do
          call_count += 1
          if call_count == 1
            { data: { confidence: 0.8, recommendation: 'approve', issues: [], explanation: 'Good.' }, valid: true }
          else
            { data: { confidence: 0.78, recommendation: 'approve', issues: [], explanation: 'Good too.' }, valid: true }
          end
        end
      end

      it 'declares a tie' do
        result = host.review_experiment(input: 'q', output_a: 'answer a', output_b: 'answer b')
        expect(result[:winner]).to eq(:tie)
        expect(result[:reviewed]).to be true
      end
    end

    context 'when both reviews are included in the result' do
      before do
        call_count = 0
        allow(Legion::LLM).to receive(:structured) do
          call_count += 1
          if call_count == 1
            { data: { confidence: 0.9, recommendation: 'approve', issues: [], explanation: 'A is great.' }, valid: true }
          else
            { data: { confidence: 0.6, recommendation: 'revise', issues: [], explanation: 'B is ok.' }, valid: true }
          end
        end
      end

      it 'includes review_a and review_b in result' do
        result = host.review_experiment(input: 'q', output_a: 'a', output_b: 'b')
        expect(result[:review_a]).to include(confidence: 0.9, explanation: 'A is great.')
        expect(result[:review_b]).to include(confidence: 0.6, explanation: 'B is ok.')
      end
    end

    context 'when review_output raises an error' do
      before do
        allow_any_instance_of(Legion::Extensions::Eval::Helpers::AgenticReview).to receive(:review_output).and_raise(StandardError, 'LLM unavailable')
      end

      it 'returns reviewed: false with reason' do
        result = host.review_experiment(input: 'q', output_a: 'a', output_b: 'b')
        expect(result[:reviewed]).to be false
        expect(result[:reason]).to include('experiment error')
        expect(result[:reason]).to include('LLM unavailable')
      end
    end
  end

  describe '#review_output error handling' do
    before do
      allow(Legion::LLM).to receive(:structured).and_raise(StandardError, 'LLM unavailable')
    end

    it 'returns error hash on failure' do
      result = host.review_output(input: 'q', output: 'a')
      expect(result[:confidence]).to eq(0.0)
      expect(result[:recommendation]).to eq('reject')
      expect(result[:explanation]).to include('LLM unavailable')
    end
  end
end
