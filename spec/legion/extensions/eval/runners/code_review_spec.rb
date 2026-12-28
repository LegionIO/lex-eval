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
        allow(described_class).to receive(:llm_review).and_return(approve_review)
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
          allow(described_class).to receive(:provider_available?).and_return(true)
          allow(described_class).to receive(:llm_review).and_return(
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
          allow(described_class).to receive(:llm_review) do |_code, _ctx, model_spec:|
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
          allow(described_class).to receive(:provider_available?).with(:bedrock).and_return(true)
          allow(described_class).to receive(:provider_available?).with(:openai).and_return(false)
          allow(described_class).to receive(:llm_review).and_return(
            { confidence: 0.8, issues: [], passed: true }
          )
        end

        it 'skips unavailable providers and cycles remaining available ones' do
          specs_received = []
          allow(described_class).to receive(:llm_review) do |_code, _ctx, model_spec:|
            specs_received << model_spec
            { confidence: 0.8, issues: [], passed: true }
          end

          result = described_class.review_generated(
            code: 'puts 1', spec_code: '', context: {},
            review_k: 3, review_models: models
          )
          # openai skipped — all 3 slots use bedrock
          expect(result[:stages][:llm_review][:k]).to eq(3)
          expect(specs_received.map { |s| s&.dig(:provider) }).to all(eq(:bedrock))
          expect(specs_received.map { |s| s&.dig(:provider) }).not_to include(:openai)
        end
      end

      context 'when review_models is nil (settings fallback)' do
        it 'reads review_models from settings when not passed' do
          allow(Legion::Settings).to receive(:dig).with(:codegen, :self_generate, :validation).and_return(
            { llm_review: true, syntax_check: false, review_k: 2, review_models: [{ provider: :bedrock, model: 'claude-sonnet' }] }
          )
          allow(described_class).to receive(:provider_available?).with(:bedrock).and_return(true)

          specs_received = []
          allow(described_class).to receive(:llm_review) do |_code, _ctx, model_spec:|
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
          allow(described_class).to receive(:llm_review).and_return(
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

        it 'uses the first available model when the first entry is disabled' do
          allow(described_class).to receive(:provider_available?).with(:azure).and_return(false)
          allow(described_class).to receive(:provider_available?).with(:bedrock).and_return(true)

          spec_received = nil
          allow(described_class).to receive(:llm_review) do |_code, _ctx, model_spec:|
            spec_received = model_spec
            { confidence: 0.8, issues: [], passed: true }
          end

          described_class.review_generated(
            code: 'puts 1', spec_code: '', context: {},
            review_k: 1, review_models: models
          )
          expect(spec_received&.dig(:provider)).to eq(:bedrock)
        end

        it 'falls back to nil model_spec when all providers are unavailable' do
          allow(described_class).to receive(:provider_available?).and_return(false)

          spec_received = :unset
          allow(described_class).to receive(:llm_review) do |_code, _ctx, model_spec:|
            spec_received = model_spec
            { confidence: 0.8, issues: [], passed: true }
          end

          described_class.review_generated(
            code: 'puts 1', spec_code: '', context: {},
            review_k: 1, review_models: models
          )
          expect(spec_received).to be_nil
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

        it 'dispatches the exact route with one attempt and the bounded output budget' do
          result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {}, review_models: [pinned_route])

          expect(result.dig(:stages, :llm_review)).to include(
            passed: true, provider: :vllm, instance: 'helios-0001', model: 'reviewer',
            max_tokens: 2048, maximum_attempts: 1, metadata: hash_including(request_id: 'req-local')
          )
          expect(Legion::LLM).to have_received(:structured).once.with(
            hash_including(provider: :vllm, instance: 'helios-0001', model: 'reviewer',
                           max_tokens: 2048, maximum_attempts: 1, include_metadata: true)
          )
        end

        it 'dispatches an independently pinned second provider without selecting a fallback' do
          alternate = pinned_route.merge(provider: :ollama, instance: 'separate-trial')
          result = described_class.review_generated(code: 'puts 1', spec_code: '', context: {}, review_models: [alternate])

          expect(result).to include(passed: true, verdict: 'approve')
          expect(Legion::LLM).to have_received(:structured).once.with(
            hash_including(**alternate, include_metadata: true)
          )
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
          expect(result.dig(:stages, :llm_review, :error)).to include('multi-review panel')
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
