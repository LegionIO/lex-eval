# frozen_string_literal: true

require 'legion/extensions/eval/runners/agentic_review'
require 'legion/extensions/eval/evaluators/security_evaluator'

module Legion
  module Extensions
    module Eval
      module Helpers
        class CodeReview
          include Legion::Logging::Helper
          include Legion::Settings::Helper

          PINNED_ROUTE_KEYS = %i[provider instance model max_tokens maximum_attempts].freeze
          PINNED_CONTROL_KEYS = %i[instance max_tokens maximum_attempts].freeze

          def initialize(spec_runner: nil, measured_review_context: false, **)
            @local_spec_runner = spec_runner
            @measured_review_context = measured_review_context
          end

          def review_generated(code:, spec_code:, context: {}, review_k: nil, review_models: nil, **extra)
            perform_code_review(code: code, spec_code: spec_code, context: context, review_k: review_k,
                                review_models: review_models, extra: extra)
          end

          def perform_code_review(code:, spec_code:, context:, review_k:, review_models:, extra:, project_runner: nil, **)
            # The optional MCP service owns the existing codegen validation switches.
            validation = Legion::Settings.dig(:codegen, :self_generate, :validation)
            stages = {}
            issues = []
            if (stage = review_control_failure(review_models: review_models, validation: validation, extra: extra))
              stages[:llm_review] = stage
              return build_result(passed: false, verdict: 'reject', stages: stages, issues: stage[:issues], confidence: 0.0,
                                  source: { code: code, spec_code: spec_code }, extra: extra.except(:instance, :maximum_attempts, :include_metadata))
            end

            unless valid_source?(code: code, spec_code: spec_code)
              return build_result(passed: false, verdict: 'reject', stages: stages, issues: ['invalid code or spec body'],
                                  confidence: 0.0, source: { code: code, spec_code: spec_code }, extra: extra)
            end

            # Stage 1: Syntax check
            unless validation && validation[:syntax_check] == false
              stages[:syntax] = check_syntax(code, spec_code)
              unless stages[:syntax][:passed]
                return build_result(passed: false, verdict: 'reject', stages: stages,
                                    issues: stages[:syntax][:errors], confidence: 0.0,
                                    source: { code: code, spec_code: spec_code }, extra: extra)
              end
            end

            # Stage 2: Security check
            stages[:security] = check_security(code)
            unless stages[:security][:passed]
              issues.concat(stages[:security][:flagged].map { |f| "security: #{f[:pattern]} on line #{f[:line]}" })
              return build_result(passed: false, verdict: 'reject', stages: stages, issues: issues, confidence: 0.0,
                                  source: { code: code, spec_code: spec_code }, extra: extra)
            end

            # Mind Growth submits no spec body. An explicitly supplied suite
            # must provide evidence when the host requires spec checks.
            specs = if project_runner
                      project_runner.run(code: code)
                    else
                      run_specs(code: code, spec_code: spec_code, validation: validation)
                    end
            if specs
              stages[:specs] = specs
              unless specs[:passed]
                detail = [specs[:output], specs[:errors]].compact.reject(&:empty?).join("\n")
                issues << "specs failed: #{detail}"
                return build_result(passed: false, verdict: 'revise', stages: stages, issues: issues, confidence: 0.2,
                                    source: { code: code, spec_code: spec_code }, extra: extra)
              end
            end

            # Stage 4: LLM review (optional)
            if validation && validation[:llm_review]
              review_context = measured_review_context(context: context, stages: stages)
              stages[:llm_review] = review_panel(code: code, context: review_context, count: review_k, models: review_models, validation: validation)
              issues.concat(stages[:llm_review][:issues])
            end

            complete_review(stages: stages, issues: issues, validation: validation,
                            code: code, spec_code: spec_code, extra: extra)
          end

          # A local measurement is behavioral evidence, never approval.
          def evaluate_behavior(code:, spec_code:, **)
            stages = {}
            return { passed: false, stages: stages, reason: :spec_operation_required } unless @local_spec_runner
            unless valid_source?(code: code, spec_code: spec_code) && spec_code.is_a?(String) && !spec_code.strip.empty?
              return { passed: false, stages: stages, reason: :invalid_behavior_input }
            end

            validation = Legion::Settings.dig(:codegen, :self_generate, :validation)
            return { passed: false, stages: stages, reason: :spec_execution_disabled } unless validation && validation[:run_specs] == true

            stages[:syntax] = check_syntax(code, spec_code)
            return { passed: false, stages: stages } unless stages[:syntax][:passed]

            stages[:security] = check_security(code)
            return { passed: false, stages: stages } unless stages[:security][:passed]

            stages[:specs] = run_specs(code: code, spec_code: spec_code, validation: validation)
            { passed: stages[:specs][:passed] == true, stages: stages }
          end

          def review_control_failure(review_models:, validation:, extra:, **)
            models = review_models
            models = validation[:review_models] if models.nil? && validation && validation[:llm_review]
            route, route_error = pinned_review_route(models: models)
            direct = !extra[:instance].nil? || !extra[:maximum_attempts].nil?
            controlled = route || direct
            return if route && !route_error && !direct && native_logical_review_enabled?(validation: validation)
            return unless route_error || controlled

            stage = unavailable_review(reason: route_error || 'native_review_controls_unsupported')
            stage[:status] = :unsupported if controlled
            stage
          end

          def native_logical_review_enabled?(validation:, **)
            validation && validation[:llm_review] && Legion::Extensions::Eval::Helpers::NativeReview.available? &&
              Legion::Extensions::Eval::Helpers::NativeReview.retry_bound?
          end

          def review_project_file(code:, context:, runner:, **)
            perform_code_review(code: code, spec_code: nil, context: context, review_k: nil, review_models: nil,
                                extra: {}, project_runner: runner)
          end

          def measured_review_context(context:, stages:, **)
            return context unless @measured_review_context

            measured = stages.transform_values { |stage| stage.slice(:passed, :exit_code, :evidence) }
            return { supplied_context: context, native_measured_stages: measured } unless context.is_a?(Hash)

            context.except(:native_measured_stages, 'native_measured_stages').merge(native_measured_stages: measured)
          end

          def complete_review(stages:, issues:, validation:, code:, spec_code:, extra:, **)
            # An installed Factory can provide an advisory score. Requiring it is explicit.
            gate = validation && validation[:quality_gate]
            required = gate && gate[:enabled]
            assess_quality(stages: stages, issues: issues, required: required, threshold: gate && gate[:threshold]) unless required == false

            confidence = calculate_confidence(stages, quality_gate_enabled: required == true)
            verdict = review_verdict(stages: stages, required: required, confidence: confidence)

            build_result(passed: verdict == 'approve', verdict: verdict, stages: stages, issues: issues, confidence: confidence,
                         source: { code: code, spec_code: spec_code }, extra: extra)
          end

          def review_verdict(stages:, required:, confidence:, **)
            review = stages[:llm_review]
            return review[:recommendation] == 'reject' ? 'reject' : 'revise' if review && !stage_passed?(review)
            return 'reject' if required && stages.dig(:quality_gate, :error)
            return 'revise' if required && stages.dig(:quality_gate, :pass) != true

            confidence >= settings[:review][:minimum_confidence] ? 'approve' : 'revise'
          end

          def review_panel(code:, context:, count:, models:, validation:, **)
            count = validation[:review_k] if count.nil?
            models = validation[:review_models] if models.nil?
            unless count.nil? || (count.is_a?(Integer) && count.positive?)
              return { passed: false, recommendation: 'reject', confidence: 0.0, issues: ['review_k must be a positive integer'] }
            end

            return unavailable_review(reason: 'review_models must be an array of route hashes') unless models.nil? || (models.is_a?(Array) && models.all?(Hash))

            route, route_error = pinned_review_route(models: models)
            return unavailable_review(reason: route_error) if route_error

            if route
              return unavailable_review(reason: 'a pinned review route cannot satisfy a multi-review panel') if count && count > 1

              return llm_review(code, context, model_spec: route)
            end
            return adversarial_llm_review(code, context, count: count, models: models) if count && count > 1

            llm_review(code, context, model_spec: build_model_assignments(1, models).first)
          end

          def pinned_review_route(models:, **)
            return [nil, nil] unless models.is_a?(Array) && models.any? { |spec| pinned_route_spec?(spec) }
            return [nil, 'a pinned review requires exactly one route'] unless models.one?

            spec = models.first
            return [nil, 'pinned review route must be a hash'] unless spec.is_a?(Hash)

            normalized = normalize_review_model(spec)
            missing = PINNED_ROUTE_KEYS.select { |key| blank_review_pin?(normalized[key]) }
            return [nil, "pinned review route missing #{missing.join(', ')}"] unless missing.empty?

            error = pinned_route_error(normalized)
            return [nil, error] if error

            [normalized.slice(*PINNED_ROUTE_KEYS), nil]
          end

          def pinned_route_spec?(spec)
            spec.is_a?(Hash) && normalize_review_model(spec).keys.intersect?(PINNED_CONTROL_KEYS)
          end

          def normalize_review_model(spec)
            spec.transform_keys { |key| key.respond_to?(:to_sym) ? key.to_sym : key }
          end

          def blank_review_pin?(value)
            value.nil? || ((value.is_a?(String) || value.is_a?(Symbol)) && value.to_s.strip.empty?)
          end

          def pinned_route_error(route)
            return 'pinned review route provider, instance and model must be non-empty text' unless
              %i[provider instance model].all? { |key| (route[key].is_a?(String) || route[key].is_a?(Symbol)) && !blank_review_pin?(route[key]) }
            return 'pinned review route model must be an exact model name, not a routing alias' if auto_routing_model?(route[:model])
            return 'pinned review route max_tokens must be a positive integer' unless route[:max_tokens].is_a?(Integer) && route[:max_tokens].positive?
            return 'pinned review route maximum_attempts must be 1' unless route[:maximum_attempts] == 1

            nil
          end

          def auto_routing_model?(value)
            aliases = Array(Legion::Settings.dig(:llm, :router, :auto_routing_model_aliases))
                      .map { |entry| entry.to_s.strip.downcase }.reject(&:empty?)
            aliases = %w[legionio auto copilot-utility-small] if aliases.empty?
            aliases.include?(value.to_s.strip.downcase)
          end

          def unavailable_review(reason:, **)
            { passed: false, recommendation: 'reject', confidence: 0.0, error: reason, issues: [reason] }
          end

          def build_model_assignments(count, models)
            return Array.new(count) { nil } if models.nil? || models.empty?

            Array.new(count) { |i| models[i % models.size] }
          end

          def adversarial_llm_review(code, context, count:, models: [], **)
            assignments = build_model_assignments(count, models)

            reviews = assignments.map { |spec| llm_review(code, context, model_spec: spec) }

            approvals = reviews.count { |review| stage_passed?(review) }
            rejections = count - approvals
            all_issues = reviews.flat_map { |r| r[:issues] || [] }.uniq
            rejects = reviews.count { |review| review[:recommendation] == 'reject' }
            recommendation = if reviews.any? { |review| review[:error] } || rejects * 2 > count
                               'reject'
                             elsif approvals > rejections
                               'approve'
                             else
                               'revise'
                             end

            {
              passed:         recommendation == 'approve',
              recommendation: recommendation,
              issues:         all_issues,
              confidence:     reviews.sum { |r| r[:confidence] }.fdiv(count),
              k:              count,
              approvals:      approvals,
              rejections:     rejections,
              reviews:        reviews
            }
          end

          def valid_source?(code:, spec_code:, **)
            code.is_a?(String) && !code.strip.empty? && (spec_code.nil? || spec_code.is_a?(String))
          end

          def check_syntax(code, spec_code)
            errors = []
            begin
              RubyVM::InstructionSequence.compile(code)
            rescue SyntaxError => e
              handle_exception(e, level: :warn, operation: :check_syntax, target: :code)
              errors << "code: #{e.message}"
            end

            if spec_code && !spec_code.empty?
              begin
                RubyVM::InstructionSequence.compile(spec_code)
              rescue SyntaxError => e
                handle_exception(e, level: :warn, operation: :check_syntax, target: :spec)
                errors << "spec: #{e.message}"
              end
            end

            { passed: errors.empty?, errors: errors }
          end

          def check_security(code)
            evaluator = Legion::Extensions::Eval::Evaluators::SecurityEvaluator.new
            evaluator.check(code: code)
          end

          def run_specs(code:, spec_code:, validation:, **)
            return unless validation && validation[:run_specs] && !spec_code.nil?
            return { passed: false, output: '', errors: 'run_specs must be a boolean', exit_code: -1 } unless validation[:run_specs] == true
            return { passed: false, output: '', errors: 'spec execution requires an allowed spec operation', exit_code: -1 } unless @local_spec_runner

            @local_spec_runner.run(code: code, spec_code: spec_code)
          end

          def llm_review(code, context, model_spec: nil, **)
            normalized = model_spec&.transform_keys { |key| key.respond_to?(:to_sym) ? key.to_sym : key }
            if normalized && pinned_route_spec?(normalized)
              _route, route_error = pinned_review_route(models: [normalized])
              return unavailable_review(reason: route_error) if route_error

            end

            controls = normalized ? normalized.slice(:instance, :max_tokens, :maximum_attempts) : {}
            result = Legion::Extensions::Eval::Runners::AgenticReview.review_output(
              input:            context,
              output:           code,
              review_prompt:    'Review this generated Ruby code for correctness, safety, and Legion conventions.',
              model:            normalized&.dig(:model),
              provider:         normalized&.dig(:provider),
              include_metadata: true,
              **controls
            )

            threshold = settings[:review][:minimum_confidence]
            passed = result[:recommendation] == 'approve' && result[:confidence] >= threshold
            issues = Array(result[:issues]).dup
            issues << "approval confidence #{result[:confidence]} below #{threshold}" if result[:recommendation] == 'approve' && !passed
            issues << result[:explanation] if !passed && issues.empty?
            review = {
              passed:         passed,
              recommendation: result[:recommendation],
              issues:         issues,
              confidence:     result[:confidence],
              provider:       normalized&.dig(:provider),
              model:          normalized&.dig(:model)
            }
            review.merge!(result.slice(:error, :metadata, :status))
          end

          def assess_quality(stages:, issues:, required:, threshold:, **)
            # Factory is an optional extension.
            if defined?(Legion::Extensions::Factory::Helpers::QualityGate)
              result = run_quality_gate(stages, threshold: threshold)
            elsif required
              result = { pass: false, error: 'lex-factory unavailable' }
            else
              return
            end

            stages[:quality_gate] = result
            return if result[:pass] == true

            reason = result[:error] || "aggregate #{result[:aggregate]} below threshold #{result[:threshold]}"
            issues << "quality gate failed: #{reason}"
          end

          def run_quality_gate(stages, threshold:, **)
            kwargs = quality_gate_dimensions(stages)
            kwargs[:threshold] = threshold unless threshold.nil?
            result = Legion::Extensions::Factory::Helpers::QualityGate.score(**kwargs)
            # Factory before 0.1.9 converted absent stages to zero. For a
            # partial review require confirmation of the exact input scores.
            if kwargs.value?(nil) && result.is_a?(Hash) && result[:scores] != kwargs.except(:threshold)
              return { pass: false, error: 'partial reviews require lex-factory 0.1.9 or later' }
            end
            return { pass: false, error: 'no observed check has positive weight' } if result in { pass: false, aggregate: nil }
            return result if result.is_a?(Hash) && result[:aggregate].is_a?(Numeric) && result[:aggregate].between?(0, 1)

            { pass: false, error: 'invalid quality gate result' }
          rescue NameError, TypeError, ArgumentError, FrozenError => e
            raise e
          rescue StandardError => e
            handle_exception(e, level: :warn, operation: :run_quality_gate)
            { pass: false, error: e.message }
          end

          def quality_gate_dimensions(stages)
            {
              completeness: stage_passed?(stages[:syntax]) ? 1.0 : 0.0,
              correctness:  qg_correctness(stages[:specs]),
              quality:      stages.dig(:llm_review, :confidence),
              security:     stage_passed?(stages[:security]) ? 1.0 : 0.0
            }
          end

          def qg_correctness(specs_stage)
            return unless specs_stage

            stage_passed?(specs_stage) ? 1.0 : 0.3
          end

          def stage_passed?(stage)
            stage&.dig(:passed) == true
          end

          def calculate_confidence(stages, quality_gate_enabled: false, **)
            scores = stage_scores(stages, quality_gate_enabled: quality_gate_enabled)
            return 0.5 if scores.empty?

            scores.sum / scores.size
          end

          def stage_scores(stages, quality_gate_enabled: false, **)
            scores = []
            scores << (stage_passed?(stages[:syntax]) ? 1.0 : 0.0) if stages[:syntax]
            scores << (stage_passed?(stages[:security]) ? 1.0 : 0.0) if stages[:security]
            scores << (stage_passed?(stages[:specs]) ? 1.0 : 0.3) if stages[:specs]
            scores << stages.dig(:llm_review, :confidence) if stages[:llm_review]
            scores << stages.dig(:quality_gate, :aggregate) if quality_gate_enabled && stages.dig(:quality_gate, :aggregate)
            scores
          end

          def build_result(passed:, verdict:, stages:, issues:, confidence:, source: {}, extra: {}, **)
            result = { passed: passed, verdict: verdict, confidence: confidence, stages: stages, issues: issues }
            result[:code] = source[:code]
            result[:spec_code] = source[:spec_code]
            extra.each { |k, v| result[k] = v unless result.key?(k) }
            result
          end
        end
      end
    end
  end
end
