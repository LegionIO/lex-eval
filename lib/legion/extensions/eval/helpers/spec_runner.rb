# frozen_string_literal: true

require 'rbconfig'
require 'tmpdir'
require 'digest/sha2'
require 'legion/json'
require 'legion/logging'
require 'legion/extensions/eval/settings'
require 'legion/extensions/eval/helpers/source_snapshot'

module Legion
  module Extensions
    module Eval
      module Helpers
        # The calling operation supplies approved fixtures. A temporary directory
        # isolates each suite's files but cannot sandbox arbitrary Ruby.
        class SpecRunner
          EXAMPLE_STATUSES = %w[passed failed pending].freeze

          include Legion::JSON::Helper
          include Legion::Logging::Helper
          include Legion::Settings::Helper

          # The admitted operation selects a bytes-only verifier, never a job flag.
          def self.for_batch_verifier(sealed_data: nil, **)
            BatchVerifier.new(sealed_data: sealed_data)
          end

          def self.for_inert_snapshot(source_snapshot:, **)
            InertSnapshot.new(source_snapshot: source_snapshot)
          end

          def initialize(evidence: false, source_snapshot: nil, **)
            @source_snapshot = Legion::Extensions::Eval::Helpers::SourceSnapshot.new(snapshot: source_snapshot) unless source_snapshot.nil?
            @evidence = evidence == true || !@source_snapshot.nil?
          end

          def run(code:, spec_code:, **)
            log.debug 'operation=run_specs status=received'
            return failure(reason: 'nonempty code and specs are required') if code.strip.empty? || spec_code.strip.empty?
            return failure(reason: 'a local RSpec bundle is required') unless ENV['BUNDLE_GEMFILE'] && Gem.loaded_specs.key?('rspec-core')

            policy = settings[:review]
            timeout = policy[:spec_timeout_seconds]
            size = policy[:spec_output_bytes]
            return failure(reason: 'invalid spec limits') unless timeout.is_a?(Integer) && timeout.positive? && size.is_a?(Integer) && size.positive?

            Dir.mktmpdir('legion-eval') do |dir|
              Dir.mkdir(File.join(dir, 'spec'))
              Dir.mkdir(File.join(dir, 'tmp'))
              stage_candidate(dir: dir, code: code)
              File.binwrite(File.join(dir, '.rspec'), rspec_options)
              File.binwrite(File.join(dir, 'spec', 'generated_spec.rb'), spec_code)
              digests = source_digests(dir: dir) if @evidence
              status = execute(dir: dir, timeout: timeout, size: size)
              return failure(reason: "specs timed out after #{timeout}s") unless status

              report(dir: dir, status: status, size: size, digests: digests)
            end
          rescue IOError, SystemCallError, Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :run_specs)
            failure(reason: 'spec run could not produce a valid report')
          end

          def stage_candidate(dir:, code:, **)
            if @source_snapshot
              @source_snapshot.stage(dir: dir, code: code)
            else
              File.binwrite(File.join(dir, 'generated.rb'), code)
            end
            # Historical candidate-based A specs also read an independent copy.
            File.binwrite(File.join(dir, 'candidate_a.rb'), code)
          end

          def rspec_options
            "--require ./generated.rb\n"
          end

          def execute(dir:, timeout:, size:, **)
            arguments = %w[exec rspec]
            @source_snapshot&.lib_paths(dir: dir)&.each { |path| arguments.push('-I', path) }
            arguments.push('--format', 'json', '--out', 'tmp/rspec_results.json', '--format', 'progress', '--out', 'tmp/rspec_progress.txt')
            pid = ::Process.spawn(
              environment(dir: dir), RbConfig.ruby, Gem.bin_path('bundler', 'bundle'),
              *arguments,
              chdir: dir, pgroup: true, in: File::NULL, out: File::NULL, err: File::NULL,
              unsetenv_others: true, close_others: true, rlimit_fsize: size
            )
            log.debug "operation=run_specs pid=#{pid} status=started"
            waiter = ::Process.detach(pid)
            complete = waiter.join(timeout)
            waiter.value if complete
          ensure
            stop_suite(waiter: waiter) if waiter && !complete
          end

          # Kill the entire private group before reaping its leader. Only
          # terminating the Bundler process could leave running descendants.
          def stop_suite(waiter:, **)
            ::Process.kill('KILL', -waiter.pid)
          rescue Errno::ESRCH => e
            handle_exception(e, level: :warn, operation: :stop_spec_suite)
          ensure
            waiter.join
          end

          def environment(dir:, **)
            environment = {
              'HOME' => dir, 'TMPDIR' => File.join(dir, 'tmp'), 'PATH' => "#{File.dirname(RbConfig.ruby)}:/usr/bin:/bin",
              'GEM_HOME' => Gem.dir, 'GEM_PATH' => Gem.path.join(File::PATH_SEPARATOR),
              'BUNDLE_GEMFILE' => ENV.fetch('BUNDLE_GEMFILE'), 'BUNDLE_LOCKFILE' => ENV.fetch('BUNDLE_LOCKFILE', nil),
              'BUNDLE_FROZEN' => 'true', 'BUNDLE_AUTO_INSTALL' => 'false', 'BUNDLE_IGNORE_CONFIG' => 'true',
              'LEGION_DNS_BOOTSTRAP' => 'false',
              'GROWTH_CANDIDATE_A' => File.join(dir, 'candidate_a.rb')
            }
            %w[RUBYLIB LANG LC_ALL BUNDLE_PATH BUNDLE_WITHOUT].each do |key|
              environment[key] = ENV[key] if ENV.key?(key)
            end
            environment
          end

          def report(dir:, status:, size:, digests:, **)
            exit_code = status.exitstatus
            return failure(reason: 'spec process terminated') unless exit_code

            path = File.join(dir, 'tmp', 'rspec_results.json')
            return failure(reason: 'missing spec report', exit_code: exit_code) unless File.file?(path) && File.size(path).between?(1, size)

            bytes = File.binread(path, size)
            result = json_load(bytes)
            return failure(reason: 'invalid spec report', exit_code: exit_code) unless result.is_a?(Hash) && result[:summary].is_a?(Hash)

            passed = status.success? && verified?(result: result)
            response = { passed: passed, output: result[:summary_line].to_s, errors: passed ? '' : 'specs failed or no example passed', exit_code: exit_code }
            return response unless @evidence

            evidence = execution_evidence(dir: dir, status: status, result: result, bytes: bytes, digests: digests)
            return failure(reason: 'spec evidence does not match execution', exit_code: exit_code) unless evidence

            response.merge(evidence: evidence)
          end

          def source_digests(dir:, **)
            if @source_snapshot
              return @source_snapshot.digests(dir: dir).merge(spec_sha256: Digest::SHA256.file(File.join(dir, 'spec', 'generated_spec.rb')).hexdigest)
            end

            { code_sha256: Digest::SHA256.file(File.join(dir, 'generated.rb')).hexdigest,
              spec_sha256: Digest::SHA256.file(File.join(dir, 'spec', 'generated_spec.rb')).hexdigest }
          end

          def execution_evidence(dir:, status:, result:, bytes:, digests:, **)
            return unless digests == source_digests(dir: dir) && status.pid.is_a?(Integer) && status.pid.positive?

            rows = result[:examples]
            counts = evidence_counts(result: result, rows: rows)
            return unless counts

            examples = rows.map do |row|
              { id: Digest::SHA256.hexdigest(json_dump([digests[:spec_sha256], row[:id]])), status: row[:status] }
            end
            expectation_failures = rows.each_with_index.filter_map do |row, index|
              exception = row[:exception]
              examples[index][:id] if row[:status] == 'failed' && exception.is_a?(Hash) &&
                                      exception[:class] == 'RSpec::Expectations::ExpectationNotMetError'
            end
            evidence = digests.merge(pid: status.pid, exit_code: status.exitstatus, report_sha256: Digest::SHA256.hexdigest(bytes),
                                     counts: counts, examples: examples, expectation_failures: expectation_failures)
            evidence.merge(evidence_sha256: Digest::SHA256.hexdigest(json_dump(evidence)))
          end

          def evidence_counts(result:, rows:, **)
            counts = result[:summary].values_at(:example_count, :failure_count, :pending_count, :errors_outside_of_examples_count)
            return unless counts.all? { |value| value.is_a?(Integer) && value >= 0 }
            return unless evidence_rows?(rows: rows) && rows.size == counts.first
            return unless rows.map { |row| row[:id] }.uniq.size == rows.size

            passed, failed, pending = EXAMPLE_STATUSES.map { |state| rows.count { |row| row[:status] == state } }
            return unless counts.values_at(1, 2) == [failed, pending]

            { examples: counts.first, passed: passed, failures: failed, pending: pending, errors: counts.last }
          end

          def evidence_rows?(rows:, **)
            rows.is_a?(Array) && rows.all? do |row|
              row.is_a?(Hash) && row[:id].is_a?(String) && !row[:id].empty? && EXAMPLE_STATUSES.include?(row[:status])
            end
          end

          def verified?(result:, **)
            case result
            in { summary: { example_count: Integer => count, failure_count: 0, pending_count: Integer => pending, errors_outside_of_examples_count: 0 },
                 examples: Array => examples }
              pending.between?(0, count - 1) && examples.size == count &&
                examples.count { |row| row.is_a?(Hash) && row[:status] == 'passed' } == count - pending &&
                examples.count { |row| row.is_a?(Hash) && row[:status] == 'pending' } == pending
            else
              false
            end
          end

          def failure(reason:, exit_code: -1, **)
            log.warn "operation=run_specs status=unassessed reason=#{reason}"
            { passed: false, output: '', errors: reason, exit_code: exit_code }
          end

          # Preserve the canonical loader and setup as evidence only. RSpec adds
          # ./lib to its load path even without -I, so stage outside that tree.
          class InertSnapshot < Legion::Extensions::Eval::Helpers::SpecRunner
            def initialize(source_snapshot:, **)
              super(evidence: true)
              @snapshot = Legion::Extensions::Eval::Helpers::SourceSnapshot.new(snapshot: source_snapshot)
              @target_path = source_snapshot.fetch(:target_path).to_s.dup.freeze
            end

            def run(code:, spec_code:, **)
              unless [code, spec_code].all? { |source| source.is_a?(String) && source.valid_encoding? && !source.include?("\0") }
                return failure(reason: 'invalid snapshot input')
              end

              super
            end

            def stage_candidate(dir:, code:, **)
              @snapshot.stage(dir: File.join(dir, 'snapshot'), code: code)
            end

            def rspec_options
              ''
            end

            def source_digests(dir:, **)
              @snapshot.digests(dir: File.join(dir, 'snapshot')).merge(
                spec_sha256:        Digest::SHA256.file(File.join(dir, 'spec', 'generated_spec.rb')).hexdigest,
                candidate_delivery: 'inert_snapshot'
              )
            end

            def environment(dir:, **)
              super.except('RUBYLIB').merge('GROWTH_CANDIDATE_A' => File.realpath(File.join(dir, 'snapshot', @target_path)))
            end
          end
          private_constant :InertSnapshot

          # The admitted batch verifier keeps candidate bytes inert and stages
          # only the separately pinned input for trusted checks.
          class BatchVerifier < Legion::Extensions::Eval::Helpers::SpecRunner
            def initialize(sealed_data:, **)
              super(evidence: true)
              return if sealed_data.nil?

              @sealed_data = if sealed_data in { path: String => path, sha256: String => digest, **nil }
                               { path: path.dup.freeze, sha256: digest.dup.freeze }.freeze
                             else
                               {}
                             end
            end

            def rspec_options
              ''
            end

            def execute(dir:, timeout:, size:, **)
              return super unless @sealed_data

              path, digest = @sealed_data.values_at(:path, :sha256)
              limit = settings[:review][:project_input_bytes]
              raise IOError unless limit.is_a?(Integer) && limit.positive? && path && File.realpath(path) == path

              bytes = pinned_bytes(path: path, digest: digest, limit: limit)
              json_load(bytes)
              destination = File.join(dir, 'tmp', 'transfer-data.json')
              File.binwrite(destination, bytes)
              File.chmod(0o400, destination)
              status = super
              pinned_bytes(path: destination, digest: digest, limit: limit)
              pinned_bytes(path: path, digest: digest, limit: limit)
              status
            rescue ArgumentError, IOError, SystemCallError, Legion::JSON::ParseError => e
              handle_exception(e, level: :warn, operation: :batch_verifier_input)
              raise IOError, 'invalid sealed verifier input', cause: nil
            end

            def pinned_bytes(path:, digest:, limit:, **)
              raise IOError unless File.lstat(path).file? && File.size(path).between?(1, limit)

              bytes = File.binread(path, limit + 1)
              raise IOError unless bytes && bytes.bytesize <= limit && Digest::SHA256.hexdigest(bytes) == digest

              bytes
            end

            def source_digests(dir:, **)
              super.merge(candidate_delivery: 'inert_file')
            end
          end
          private_constant :BatchVerifier
        end
      end
    end
  end
end
