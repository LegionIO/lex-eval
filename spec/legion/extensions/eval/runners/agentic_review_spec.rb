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
    let(:review_response_data) { review_result }

    it 'returns review with confidence and recommendation' do
      result = host.review_output(input: 'question', output: 'answer')
      expect(result[:confidence]).to eq(0.92)
      expect(result[:recommendation]).to eq('approve')
    end

    it 'uses direct public chat with strict local JSON parsing and normal eligible tools' do
      logger = spy('logger')
      allow_any_instance_of(Legion::Extensions::Eval::Helpers::AgenticReview).to receive(:log).and_return(logger)
      expect(described_class.review_output(input: 'query', output: 'answer')).to eq(review_result)
      expect(logger).to have_received(:unknown).once.with(a_string_including('action=llm_call', 'source=lex-eval', 'operation=agentic_review',
                                                                             'api=chat'))
      expect(Legion::LLM).to have_received(:chat).once.with(
        messages: [a_hash_including(role: 'user', content: a_string_including('query', 'answer', 'Return only a JSON object'))]
      )
    end

    it 'keeps the original error visible when the caller uses an incompatible signature' do
      allow(Legion::LLM).to receive(:chat).and_raise(ArgumentError, 'missing message')
      expect { host.review_output(input: 'q', output: 'a') }.to raise_error(ArgumentError, 'missing message')
    end

    it 'rejects an invalid recommendation or confidence even when the JSON parsed' do
      [review_result.merge(recommendation: 'unknown'), review_result.merge(confidence: '0.95'),
       review_result.merge(confidence: 2), review_result.except(:explanation)].each do |data|
        allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(data: data))
        expect(host.review_output(input: 'q', output: 'a')).to include(recommendation: 'reject', confidence: 0.0, error: 'invalid review fields')
      end
    end

    it 'uses custom review prompt when provided' do
      host.review_output(input: 'q', output: 'a', review_prompt: 'Be strict.')
      expect(Legion::LLM).to have_received(:chat).with(
        hash_including(messages: [a_hash_including(role: 'user', content: include('Be strict.'))])
      )
    end
    it 'returns the review when public chat content has string keys' do
      allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(data: {
                                                                              'confidence' => 0.8, 'recommendation' => 'approve',
                                                                       'issues' => [], 'explanation' => 'ok'
                                                                            }))
      result = host.review_output(input: 'q', output: 'a')
      expect(result[:confidence]).to eq(0.8)
      expect(result[:recommendation]).to eq('approve')
    end

    it 'rejects invalid public chat JSON without accepting a schema-wrapper result' do
      allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(content: 'not valid JSON'))
      result = host.review_output(input: 'q', output: 'a')
      expect(result[:confidence]).to eq(0.0)
      expect(result[:recommendation]).to eq('reject')
      expect(result[:explanation]).to include('invalid review JSON')
    end

    it 'preserves only actual typed terminal fields and does not forward legacy output caps' do
      response = typed_review_response(
        routing: { provider: :vllm, instance: 'reviewer', model: 'reviewer' }, request_id: 'req-local',
        tokens: { input: 5, output: 7 }, stop: { reason: 'stop' }
      )
      allow(Legion::LLM).to receive(:chat).and_return(response)
      result = host.review_output(input: 'question', output: 'answer', provider: :vllm, model: 'reviewer', max_tokens: 2048, include_metadata: true)

      expect(result).to eq(review_result.merge(metadata: {
                                                 request_id: 'req-local', routing: response.routing,
                                         tokens: { input: 5, output: 7 }, stop: { reason: 'stop' }
                                               }))
      expect(result.dig(:metadata, :output_limit)).to be_nil
      expect(Legion::LLM).to have_received(:chat).once.with(
        messages: [a_hash_including(role: 'user', content: a_string_including('question', 'answer'))], provider: :vllm, model: 'reviewer'
      )
    end

    it 'reports unsupported bounded attempts without dispatching a second public call' do
      expect(Legion::LLM).not_to receive(:chat)
      result = host.review_output(input: 'question', output: 'answer', maximum_attempts: 1)
      expect(result).to include(status: :unsupported, error: 'native_review_attempt_bound_unsupported')
    end

    it 'accepts a controlled review only with actual exact typed terminal facts' do
      response = typed_review_response(
        routing: { provider: :vllm, instance: 'review-instance', model: 'reviewer' },
        request_id: 'req-controlled', tokens: { input: 4, output: 12 }, stop: { reason: 'stop' }
      )
      allow(Legion::LLM).to receive(:chat).and_return(response)

      result = host.review_output(input: 'question', output: 'answer', provider: :vllm, model: 'reviewer', instance: 'review-instance')

      expect(result).to include(review_result)
      expect(result[:metadata]).to eq(
        request_id: 'req-controlled', routing: response.routing, tokens: { input: 4, output: 12 }, stop: { reason: 'stop' }
      )
    end

    it 'leaves a controlled review unassessed when a required typed receipt fact is absent' do
      response = typed_review_response(
        routing: { provider: :vllm, instance: 'review-instance', model: 'reviewer' },
        request_id: 'req-controlled', tokens: { input: 4 }, stop: { reason: 'stop' }
      )
      allow(Legion::LLM).to receive(:chat).and_return(response)

      result = host.review_output(input: 'question', output: 'answer', provider: :vllm, model: 'reviewer', instance: 'review-instance')

      expect(result).to include(status: :unassessed, error: 'native_review_receipt_unverified')
    end
  end

  describe '#review_with_escalation' do
    it 'preserves an unsupported attempt bound instead of dropping it or escalating another review' do
      expect(Legion::LLM).not_to receive(:chat)
      result = host.review_with_escalation(input: 'q', output: 'a', maximum_attempts: 1, include_metadata: true)
      expect(result).to include(status: :unsupported, recommendation: 'reject')
      expect(result.keys).not_to include(:action, :escalated)
    end

    it 'preserves an ordinary typed receipt when explicitly requested' do
      result = host.review_with_escalation(input: 'q', output: 'a', include_metadata: true)
      expect(result).to include(review_result.merge(action: :auto_approve, escalated: false))
      expect(result.dig(:metadata, :request_id)).to eq('req-review')
      expect(Legion::LLM).to have_received(:chat).once
    end

    it 'escalates confident rejections and requests for revision' do
      %w[reject revise].each do |recommendation|
        allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(data: {
                                                                                confidence: 0.99, recommendation: recommendation,
                                                                         explanation: 'Fails the review.'
                                                                              }))
        result = host.review_with_escalation(input: 'q', output: 'a')
        expect(result).to include(recommendation: recommendation, escalated: true)
        expect(result[:action]).not_to eq(:auto_approve)
      end
    end

    context 'high confidence (> 0.9)' do
      before do
        allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(data: {
                                                                                confidence: 0.95, recommendation: 'approve',
                                                                         issues: [], explanation: 'Good.'
                                                                              }))
      end

      it 'auto-approves' do
        result = host.review_with_escalation(input: 'q', output: 'a')
        expect(result[:action]).to eq(:auto_approve)
        expect(result[:escalated]).to be false
      end
    end

    context 'medium confidence (0.6-0.9)' do
      before do
        allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(data: {
                                                                                confidence: 0.75, recommendation: 'revise',
                                                                         issues: [{ severity: 'minor', description: 'typo' }],
                                                                         explanation: 'Mostly fine.'
                                                                              }))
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
        allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(data: {
                                                                                confidence: 0.3, recommendation: 'reject',
                                                                         issues: [{ severity: 'critical', description: 'wrong' }],
                                                                         explanation: 'Bad.'
                                                                              }))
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
      expect(Legion::LLM).not_to receive(:chat)
      result = host.review_experiment(input: 'q', output_a: 'a', output_b: 'b', maximum_attempts: 1, include_metadata: true)
      expect(result).to include(reviewed: false, status: :unsupported, reason: a_string_including('native_review_attempt_bound_unsupported'))
      expect(result).not_to have_key(:winner)
    end

    it 'preserves both actual typed review receipts' do
      first = typed_review_response(request_id: 'req-first')
      second = typed_review_response(request_id: 'req-second')
      allow(Legion::LLM).to receive(:chat).and_return(first, second)
      result = host.review_experiment(input: 'q', output_a: 'a', output_b: 'b', include_metadata: true)
      expect(result).to include(reviewed: true, winner: :tie)
      expect(result.dig(:review_a, :metadata, :request_id)).to eq('req-first')
      expect(result.dig(:review_b, :metadata, :request_id)).to eq('req-second')
      expect(Legion::LLM).to have_received(:chat).twice
    end

    # The two reviewers agreed on which retrieval log was truthful.
    # The first gave both verdicts the same confidence. The second was
    # slightly more confident in the rejection than in the approval.
    [[0.95, 0.95], [0.99, 0.98]].each do |negative, positive|
      it "chooses the accurate retrieval log with confidences #{negative} and #{positive}" do
        rejected = { recommendation: 'reject', confidence: negative, explanation: 'Missing the failure reason.' }
        approved = { recommendation: 'approve', confidence: positive, explanation: 'The reason matches the result.' }
        allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(data: rejected), typed_review_response(data: approved))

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
        allow(Legion::LLM).to receive(:chat).and_return(typed_review_response(data: first), typed_review_response(data: second))
        result = host.review_experiment(input: 'q', output_a: 'a', output_b: 'b', provider: 'vllm', model: 'model-a')
        expect(result).to include(reviewed: true, winner: winner, delta: (ca - cb).round(3), review_a: first, review_b: second)
        expect(Legion::LLM).to have_received(:chat).twice.with(
          messages: [a_hash_including(role: 'user', content: a_string_including('Return only a JSON object'))],
          model: 'model-a', provider: 'vllm'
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
        allow(Legion::LLM).to receive(:chat) do
          call_count += 1
          if call_count == 1
            typed_review_response(data: { confidence: 0.9, recommendation: 'approve', issues: [], explanation: 'Excellent.' })
          else
            typed_review_response(data: { confidence: 0.6, recommendation: 'revise', issues: [], explanation: 'Decent.' })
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
        allow(Legion::LLM).to receive(:chat) do
          call_count += 1
          if call_count == 1
            typed_review_response(data: { confidence: 0.5, recommendation: 'revise', issues: [], explanation: 'Weak.' })
          else
            typed_review_response(data: { confidence: 0.85, recommendation: 'approve', issues: [], explanation: 'Strong.' })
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
        allow(Legion::LLM).to receive(:chat) do
          call_count += 1
          if call_count == 1
            typed_review_response(data: { confidence: 0.8, recommendation: 'approve', issues: [], explanation: 'Good.' })
          else
            typed_review_response(data: { confidence: 0.78, recommendation: 'approve', issues: [], explanation: 'Good too.' })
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
        allow(Legion::LLM).to receive(:chat) do
          call_count += 1
          if call_count == 1
            typed_review_response(data: { confidence: 0.9, recommendation: 'approve', issues: [], explanation: 'A is great.' })
          else
            typed_review_response(data: { confidence: 0.6, recommendation: 'revise', issues: [], explanation: 'B is ok.' })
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
      allow(Legion::LLM).to receive(:chat).and_raise(StandardError, 'LLM unavailable')
    end

    it 'returns error hash on failure' do
      result = host.review_output(input: 'q', output: 'a')
      expect(result[:confidence]).to eq(0.0)
      expect(result[:recommendation]).to eq('reject')
      expect(result[:explanation]).to include('LLM unavailable')
    end
  end
end
