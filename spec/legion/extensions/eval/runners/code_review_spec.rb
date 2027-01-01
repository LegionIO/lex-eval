# frozen_string_literal: true

require 'spec_helper'
require 'support/structured_review'

RSpec.describe Legion::Extensions::Eval::Runners::CodeReview do
  describe '.review_generated' do
    let(:valid_code) do
      <<~RUBY
        # frozen_string_literal: true

        module Legion
          module Generated
            module_function

            def greet(name:)
              { success: true, greeting: "Hello \#{name}" }
            end
          end
        end
      RUBY
    end

    let(:valid_spec) do
      <<~RUBY
        require 'rspec'
        RSpec.describe 'greet' do
          it 'works' do
            expect(true).to be true
          end
        end
      RUBY
    end

    let(:syntax_error_code) { 'def foo(' }

    it 'fails fast on syntax error' do
      result = described_class.review_generated(code: syntax_error_code, spec_code: '', context: {})
      expect(result[:passed]).to be false
      expect(result[:verdict]).to eq('reject')
      expect(result[:stages][:syntax][:passed]).to be false
    end

    it 'fails on security violations' do
      dangerous = "system('rm -rf /')"
      result = described_class.review_generated(code: dangerous, spec_code: '', context: {})
      expect(result[:passed]).to be false
      expect(result[:stages][:security][:passed]).to be false
    end

    it 'passes syntax and security for clean code with validation disabled' do
      allow(Legion::Settings).to receive(:dig).and_return(nil)
      allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({
                                                                                                        syntax_check: true,
                                                                                                        run_specs:    false,
                                                                                                        llm_review:   false,
                                                                                                        quality_gate: { enabled: false }
                                                                                                      })

      result = described_class.review_generated(code: valid_code, spec_code: valid_spec, context: {})
      expect(result[:passed]).to be true
      expect(result[:verdict]).to eq('approve')
      expect(result[:stages][:syntax][:passed]).to be true
      expect(result[:stages][:security][:passed]).to be true
    end

    it 'returns all stage results' do
      allow(Legion::Settings).to receive(:dig).and_return(nil)
      allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({
                                                                                                        syntax_check: true,
                                                                                                        run_specs:    false,
                                                                                                        llm_review:   false,
                                                                                                        quality_gate: { enabled: false }
                                                                                                      })

      result = described_class.review_generated(code: valid_code, spec_code: '', context: {})
      expect(result[:stages]).to have_key(:syntax)
      expect(result[:stages]).to have_key(:security)
    end

    it 'calculates confidence score' do
      allow(Legion::Settings).to receive(:dig).and_return(nil)
      allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({
                                                                                                        syntax_check: true,
                                                                                                        run_specs:    false,
                                                                                                        llm_review:   false,
                                                                                                        quality_gate: { enabled: false }
                                                                                                      })

      result = described_class.review_generated(code: valid_code, spec_code: '', context: {})
      expect(result[:confidence]).to be_a(Float)
      expect(result[:confidence]).to be > 0.0
    end

    context 'when lex-factory QualityGate is available' do
      before do
        stub_const('Legion::Extensions::Factory::Helpers::QualityGate', Module.new do
          def self.score(completeness:, correctness:, quality:, security:, **opts)
            threshold = opts[:threshold] || 0.8
            values = { completeness: completeness, correctness: correctness, quality: quality, security: security }
            weights = { completeness: 0.35, correctness: 0.35, quality: 0.20, security: 0.10 }.slice(*values.compact.keys)
            aggregate = weights.sum { |key, weight| values.fetch(key) * weight } / weights.values.sum
            { pass: aggregate >= threshold, aggregate: aggregate.round(4), threshold: threshold,
              scores: { completeness: completeness, correctness: correctness, quality: quality, security: security } }
          end
        end)
      end

      it 'runs the QualityGate stage and includes it in the result' do
        allow(Legion::Settings).to receive(:dig).and_return(nil)
        allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({
                                                                                                          syntax_check: true,
                                                                                                          run_specs:    false,
                                                                                                          llm_review:   false
                                                                                                        })

        result = described_class.review_generated(code: valid_code, spec_code: '', context: {})
        expect(result[:stages]).to have_key(:quality_gate)
        expect(result[:stages][:quality_gate]).to include(:pass, :aggregate, :threshold, :scores)
      end

      it 'includes the quality_gate aggregate in confidence calculation' do
        allow(Legion::Settings).to receive(:dig).and_return(nil)
        allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({
                                                                                                          syntax_check: true,
                                                                                                          run_specs:    false,
                                                                                                          llm_review:   false
                                                                                                        })

        result = described_class.review_generated(code: valid_code, spec_code: '', context: {})
        expect(result[:confidence]).to be_a(Float)
        expect(result[:confidence]).to be > 0.0
      end

      it 'adds an issue message when QualityGate fails' do
        allow(Legion::Settings).to receive(:dig).and_return(nil)
        allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({
                                                                                                          syntax_check: true,
                                                                                                          run_specs:    false,
                                                                                                          llm_review:   false,
                                                                                                          quality_gate: { threshold: 1.1 }
                                                                                                        })

        result = described_class.review_generated(code: valid_code, spec_code: '', context: {})
        expect(result[:issues].any? { |i| i.include?('quality gate failed') }).to be true
      end

      it 'skips QualityGate when disabled in settings' do
        allow(Legion::Settings).to receive(:dig).and_return(nil)
        allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({
                                                                                                          syntax_check: true,
                                                                                                          run_specs:    false,
                                                                                                          llm_review:   false,
                                                                                                          quality_gate: { enabled: false }
                                                                                                        })

        result = described_class.review_generated(code: valid_code, spec_code: '', context: {})
        expect(result[:stages]).not_to have_key(:quality_gate)
      end

      it 'passes QualityGate stage info through to the result stages hash' do
        allow(Legion::Settings).to receive(:dig).and_return(nil)
        allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({
                                                                                                          syntax_check: true,
                                                                                                          run_specs:    false,
                                                                                                          llm_review:   false
                                                                                                        })

        result = described_class.review_generated(code: valid_code, spec_code: '', context: {})
        qg = result[:stages][:quality_gate]
        expect(qg[:scores]).to eq(completeness: 1.0, correctness: nil, quality: nil, security: 1.0)
      end
    end

    describe 'adversarial LLM review (K > 1)' do
      let(:approve_review) { { passed: true, issues: [], confidence: 0.8 } }

      before do
        allow(Legion::Settings).to receive(:dig).and_call_original
        allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({ llm_review: true, syntax_check: false })
        allow_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).to receive(:llm_review).and_return(approve_review)
      end

      context 'when review_k is passed' do
        it 'runs LLM review K times' do
          result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {}, review_k: 3)
          expect(result[:stages][:llm_review][:k]).to eq(3)
          expect(result[:stages][:llm_review][:approvals]).to eq(3)
        end
      end

      context 'when review_k defaults to 1' do
        it 'runs single LLM review' do
          result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {})
          expect(result[:stages][:llm_review]).not_to have_key(:k)
        end
      end
    end

    describe 'multi-provider adversarial review' do
      before do
        allow(Legion::Settings).to receive(:dig).and_call_original
        allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({ llm_review: true, syntax_check: false })
      end

      context 'with review_models provided' do
        let(:models) do
          [
            { provider: :bedrock, model: 'claude-sonnet' },
            { provider: :openai, model: 'gpt-4o' }
          ]
        end

        before do
          allow_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).to receive(:llm_review).and_return(
            { confidence: 0.8, issues: [], passed: true }
          )
        end

        it 'cycles models across K reviews' do
          result = described_class.review_generated(
            code: 'puts 1', spec_code: '', context: {},
            review_k: 3, review_models: models
          )
          expect(result[:stages][:llm_review][:k]).to eq(3)
        end

        it 'passes different model specs to each review' do
          specs_received = []
          allow_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).to receive(:llm_review) do |_receiver, _code, _ctx, model_spec:|
            specs_received << model_spec
            { confidence: 0.8, issues: [], passed: true }
          end

          described_class.review_generated(
            code: 'puts 1', spec_code: '', context: {},
            review_k: 3, review_models: models
          )
          # 2 models cycling across 3 slots: [bedrock, openai, bedrock]
          expect(specs_received.map { |s| s&.dig(:provider) }).to eq(%i[bedrock openai bedrock])
        end
      end

      context 'when a provider is unavailable' do
        let(:models) do
          [
            { provider: :bedrock, model: 'claude-sonnet' },
            { provider: :openai, model: 'gpt-4o' }
          ]
        end

        before do
          allow_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).to receive(:llm_review).and_return(
            { confidence: 0.8, issues: [], passed: true }
          )
        end

        it 'retains every requested route and rejects an unavailable panel member' do
          specs_received = []
          allow_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).to receive(:llm_review) do |_receiver, _code, _ctx, model_spec:|
            specs_received << model_spec
            if model_spec[:provider] == :openai
              { confidence: 0.0, issues: ['route unavailable'], passed: false, recommendation: 'reject', error: 'route unavailable' }
            else
              { confidence: 0.8, issues: [], passed: true, recommendation: 'approve' }
            end
          end

          result = described_class.review_generated(
            code: 'puts 1', spec_code: '', context: {},
            review_k: 3, review_models: models
          )
          expect(result).to include(passed: false, verdict: 'reject')
          expect(result[:stages][:llm_review][:k]).to eq(3)
          expect(specs_received.map { |spec| spec[:provider] }).to eq(%i[bedrock openai bedrock])
        end
      end

      context 'when review_models is nil (settings fallback)' do
        it 'reads review_models from settings when not passed' do
          allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return(
            { llm_review: true, syntax_check: false, review_k: 2, review_models: [{ provider: :bedrock, model: 'claude-sonnet' }] }
          )

          specs_received = []
          allow_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).to receive(:llm_review) do |_receiver, _code, _ctx, model_spec:|
            specs_received << model_spec
            { confidence: 0.8, issues: [], passed: true }
          end

          described_class.review_generated(code: 'puts 1', spec_code: '', context: {})

          expect(specs_received).not_to be_empty
          expect(specs_received.map { |s| s&.dig(:provider) }).to all(eq(:bedrock))
        end
      end

      context 'with empty review_models' do
        it 'falls back to default provider for all K' do
          allow_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).to receive(:llm_review).and_return(
            { confidence: 0.8, issues: [], passed: true }
          )
          result = described_class.review_generated(
            code: 'puts 1', spec_code: '', context: {},
            review_k: 2, review_models: []
          )
          expect(result[:stages][:llm_review][:k]).to eq(2)
        end
      end

      context 'when review_k is 1 with review_models' do
        let(:models) do
          [
            { provider: :azure, model: 'gpt-4o' },
            { provider: :bedrock, model: 'claude-sonnet' }
          ]
        end

        it 'preserves an ordinary requested route through Legion LLM without a replacement call' do
          reviewer = Legion::Extensions::Eval::Runners::AgenticReview
          allow(reviewer).to receive(:review_output).and_return(
            { confidence: 0.0, recommendation: 'reject', issues: ['route unavailable'], explanation: 'route unavailable', error: 'route unavailable' }
          )
          result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {}, review_k: 1, review_models: models)

          expect(result).to include(passed: false, verdict: 'reject')
          expect(reviewer).to have_received(:review_output).once.with(hash_including(provider: :azure, model: 'gpt-4o'))
        end

        it 'refuses malformed route sets before calling a reviewer' do
          expect_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).not_to receive(:llm_review)
          [false, true, 'reviewer', [nil]].each do |routes|
            result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {}, review_k: 1, review_models: routes)
            expect(result).to include(passed: false, verdict: 'reject')
          end
          [false, 0, -1, '2'].each do |count|
            result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {}, review_k: count, review_models: models)
            expect(result).to include(passed: false, verdict: 'reject')
          end
        end
      end

      context 'with an exact pinned review route' do
        include_context 'with a structured reviewer'
        let(:pinned_route) do
          { provider: :vllm, instance: 'helios-0001', model: 'reviewer', max_tokens: 2048, maximum_attempts: 1 }
        end

        before do
          allow(Legion::Settings).to receive(:dig).and_call_original
          allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return(
            { llm_review: true, syntax_check: false }
          )
          allow(Legion::LLM).to receive(:structured) do |**arguments|
            { data: { confidence: 0.8, recommendation: 'approve', issues: [], explanation: 'Checked.' }, valid: true,
              metadata: { request_id: 'req-local', tokens: { input: 5, output: 7 }, routing: arguments.slice(:provider, :instance, :model) } }
          end
        end

        it 'refuses controlled routes before dispatch and never echoes requested enforcement' do
          hide_const('Legion::LLM::Helper')
          [pinned_route, pinned_route.merge(provider: :ollama, instance: 'separate-trial')].each do |route|
            result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {}, review_models: [route])

            expect(result).to include(passed: false, verdict: 'reject')
            stage = result.dig(:stages, :llm_review)
            expect(stage).to include(passed: false, status: :unsupported, error: 'native_review_controls_unsupported')
            expect(stage.keys).not_to include(:instance, :maximum_attempts, :max_tokens, :metadata)
          end
          expect(Legion::LLM).not_to have_received(:structured)
        end

        it 'refuses explicit controls before specs even when the LLM stage is disabled' do
          allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return(
            { llm_review: false, run_specs: true }
          )
          expect_any_instance_of(Legion::Extensions::Eval::Helpers::CodeReview).not_to receive(:run_specs)
          requests = [{ review_models: [pinned_route] }, { instance: 'review-instance' }, { maximum_attempts: 1 },
                      { maximum_attempts: 1, include_metadata: true }]
          requests.each do |controls|
            result = described_class.review_generated(code: 'puts 1', spec_code: 'RSpec.describe("example") {}', context: {}, **controls)
            expect(result).to include(passed: false, verdict: 'reject')
            expect(result.dig(:stages, :llm_review, :status)).to eq(:unsupported)
            expect(result.keys).not_to include(:instance, :maximum_attempts, :include_metadata)
          end
          expect(Legion::LLM).not_to have_received(:structured)
        end

        it 'also refuses a controlled route supplied by existing validation settings' do
          hide_const('Legion::LLM::Helper')
          allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return(
            { llm_review: true, syntax_check: false, review_models: [pinned_route] }
          )
          result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {})

          expect(result).to include(passed: false, verdict: 'reject')
          expect(result.dig(:stages, :llm_review, :status)).to eq(:unsupported)
          expect(Legion::LLM).not_to have_received(:structured)
        end

        it 'preserves ordinary provider and model grading without requiring unsupported evidence' do
          route = pinned_route.slice(:provider, :model)
          result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {}, review_models: [route])

          expect(result).to include(passed: true, verdict: 'approve')
          expect(result.dig(:stages, :llm_review)).not_to have_key(:instance)
          expect(result.dig(:stages, :llm_review, :metadata)).to include(request_id: 'req-local')
          expect(Legion::LLM).to have_received(:structured).once.with(hash_including(**route, include_metadata: true))
        end

        it 'refuses non-text route identifiers without dispatch' do
          %i[provider instance model].each do |key|
            result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {},
                                                      review_models: [pinned_route.merge(key => 1)])
            expect(result).to include(passed: false, verdict: 'reject')
          end
          expect(Legion::LLM).not_to have_received(:structured)
        end

        it 'rejects an incomplete pin without dispatching a fallback review' do
          incomplete = pinned_route.except(:provider)

          result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {}, review_models: [incomplete])

          expect(result).to include(passed: false, verdict: 'reject')
          expect(result.dig(:stages, :llm_review, :error)).to include('provider')
          expect(Legion::LLM).not_to have_received(:structured)
        end
        it 'rejects a pinned route instead of shrinking a requested panel' do
          result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {},
                                                    review_k: 3, review_models: [pinned_route])

          expect(result).to include(passed: false, verdict: 'reject')
          expect(result.dig(:stages, :llm_review, :status)).to eq(:unsupported)
          expect(Legion::LLM).not_to have_received(:structured)
        end

        it 'rejects automatic model aliases as exact pins' do
          alias_route = pinned_route.merge(model: :auto)

          result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {}, review_models: [alias_route])

          expect(result).to include(passed: false, verdict: 'reject')
          expect(result.dig(:stages, :llm_review, :error)).to include('routing alias')
          expect(Legion::LLM).not_to have_received(:structured)
        end
      end
    end

    context 'when lex-factory QualityGate is not available' do
      it 'skips the QualityGate stage gracefully' do
        allow(Legion::Settings).to receive(:dig).and_return(nil)
        allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return({
                                                                                                          syntax_check: true,
                                                                                                          run_specs:    false,
                                                                                                          llm_review:   false
                                                                                                        })

        # Ensure QualityGate constant is absent
        hide_const('Legion::Extensions::Factory::Helpers::QualityGate') if defined?(Legion::Extensions::Factory::Helpers::QualityGate)

        result = described_class.review_generated(code: valid_code, spec_code: '', context: {})
        expect(result[:passed]).to be true
        expect(result[:stages]).not_to have_key(:quality_gate)
      end
    end
  end
end
