# frozen_string_literal: true

require 'digest/sha2'
require 'legion/json/helper'
require 'legion/extensions/eval/helpers/comparison_codec'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Authenticates a Construction-owned implementation, never candidate output.
        class ImplementationEvidence
          include Legion::JSON::Helper

          def initialize(assignment:, request:, task_context:, input_bytes:, **)
            @assignment = assignment
            @request = request
            @context = task_context
            @input_bytes = input_bytes
          end

          def valid?(candidate_material:, material:, producer:, effect:, **)
            return false unless shape?(candidate_material: candidate_material, material: material, producer: producer, effect: effect)

            observed = effect[:observed_result]
            return false unless observed[:success] == true && observed[:byte_length].is_a?(Integer) && observed[:byte_length].positive?
            return false unless bytes?(material: candidate_material, reference: observed[:reference], digest: observed[:digest]) &&
                                candidate_material[:material].bytesize == observed[:byte_length]
            return false unless bytes?(material: material, reference: material[:reference], digest: material[:digest])

            candidate = json_load(candidate_material[:material])
            implementation = json_load(material[:material])
            identity?(candidate: candidate, implementation: implementation, material: material, producer: producer) &&
              sources?(candidate: candidate, implementation: implementation) && job?(producer: producer, effect: effect)
          end

          def shape?(candidate_material:, material:, producer:, effect:, **)
            candidate_material.is_a?(Hash) && material.is_a?(Hash) && effect.is_a?(Hash) &&
              %i[observed_result effect input].all? { |key| effect[key].is_a?(Hash) } &&
              producer.is_a?(Array) && producer.size == 2 && producer.last.is_a?(Hash) && producer.last[:outputs].is_a?(Hash)
          end

          def bytes?(material:, reference:, digest:, **)
            material[:success] == true && material[:reference] == reference && material[:digest] == digest && material[:material].is_a?(String) &&
              material[:material].bytesize <= @input_bytes && Digest::SHA256.hexdigest(material[:material]) == digest
          end

          def identity?(candidate:, implementation:, material:, producer:, **)
            return false unless candidate.is_a?(Hash) && implementation.is_a?(Hash) && candidate[:schema] == 1 &&
                                candidate[:claim] == 'project_candidate' && implementation[:schema_version] == 1

            expected = @assignment.slice(:project_ref, :request_ref, :request_revision, :request_digest, :scope_ref).merge(operation_id: producer.first.to_s)
            return false unless expected.all? { |key, value| candidate[key] == value }
            return false unless candidate[:implementation_ref] == material[:reference] && candidate[:implementation_digest] == material[:digest]

            slots = producer.last[:outputs].values
            slots.any? { |slot| slot[:role] == 'implementation' && slot[:reference] == material[:reference] } &&
              implementation[:scope_ref] == @assignment[:scope_ref] && implementation[:parent_ref] == producer.last[:parent_ref] &&
              implementation[:original_request] == @assignment.slice(:project_ref, :request_ref, :request_revision, :request_digest)
          end

          def sources?(candidate:, implementation:, **)
            parent = @request[:source_manifest]
            return false unless parent.is_a?(Hash) && Legion::Extensions::Eval::Helpers::ComparisonCodec.checksum?(value: parent[:source_set_digest])
            return false unless candidate[:source_set_digest] == parent[:source_set_digest] && implementation[:parent_source_manifest] == parent
            return false unless Legion::Extensions::Eval::Helpers::ComparisonCodec.checksum?(value: implementation[:source_set_digest]) &&
                                candidate[:implementation_source_set_digest] == implementation[:source_set_digest]

            source_bytes?(candidate: candidate, implementation: implementation)
          end

          def source_bytes?(candidate:, implementation:, **)
            sources = candidate[:sources]
            entries = implementation.dig(:manifest, :entries)
            return false unless sources.is_a?(Hash) && sources.any? && entries.is_a?(Array) && entries.any? && entries.all?(Hash)

            sources = sources.transform_keys(&:to_s)
            paths = entries.map { |entry| entry[:path] }
            paths.all?(String) && paths.uniq == paths && sources.keys.sort == paths.sort &&
              entries.all? { |entry| sources[entry[:path]].is_a?(String) && sources[entry[:path]] == entry[:bytes] }
          end

          def job?(producer:, effect:, **)
            return false unless effect_identity?(producer: producer, effect: effect)

            function = Legion::Data::Model::Function[producer.last[:destination][:function_id]]
            return false unless function && function.name == 'construct' &&
                                function.runner&.namespace == 'Legion::Extensions::Developer::Build::Runners::Construction'

            task?(producer: producer, effect: effect)
          end

          def effect_identity?(producer:, effect:, **)
            operation = producer.last
            expected = @assignment.slice(:project_ref, :request_ref, :request_revision, :request_digest)
            return false unless effect[:schema] == 1 && effect[:action] == 'construct' && operation[:action] == 'construct' &&
                                effect[:destination] == operation[:destination] && effect[:request].is_a?(Hash) &&
                                expected.all? { |key, value| effect[:request][key] == value }

            scoped = @context[:tenant_id] ? effect[:request][:tenant_id] == @context[:tenant_id] : effect[:request][:scope_ref] == @assignment[:scope_ref]
            return false unless scoped && effect[:effect][:kind] == 'material' && effect[:effect][:identity] == effect[:observed_result][:reference]
            return false unless operation[:outputs].values.any? do |slot|
              slot[:role] == 'candidate' && slot[:reference] == effect[:observed_result][:reference]
            end

            true
          end

          def task?(producer:, effect:, **)
            return false unless effect[:effect][:task_id].is_a?(Integer) && effect[:effect][:task_id].positive? &&
                                Legion::Extensions::Eval::Helpers::ComparisonCodec.checksum?(value: effect[:input][:digest])

            task = Legion::Data::Model::Task[effect[:effect][:task_id]]
            return false unless task && task[:status] == 'task.completed' && task[:tenant_id] == @context[:tenant_id] &&
                                task[:function_id] == producer.last[:destination][:function_id]

            root = effect[:effect][:root_task_id]
            return false if root && root != (task[:master_id] || task[:id])

            arguments = task[:function_args]
            arguments = json_load(arguments) if arguments.is_a?(String) && arguments.bytesize <= @input_bytes
            expected = { scope_ref: @assignment[:scope_ref], operation_id: producer.first.to_s,
                         input_ref: producer.last[:input_ref], input_digest: effect[:input][:digest] }
            effect[:input][:reference] == expected[:input_ref] && arguments.is_a?(Hash) && arguments.slice(*expected.keys) == expected
          end
        end
      end
    end
  end
end
