# frozen_string_literal: true

require 'rbconfig'
require 'tmpdir'
require 'legion/json'
require 'legion/logging'
require 'legion/extensions/eval/settings'

module Legion
  module Extensions
    module Eval
      module Helpers
        # The local client supplies trusted fixtures. A temporary directory
        # isolates each suite's files but cannot sandbox arbitrary Ruby.
        class SpecRunner
          include Legion::JSON::Helper
          include Legion::Logging::Helper
          include Legion::Settings::Helper

          def run(code:, spec_code:, **)
            return failure(reason: 'nonempty code and specs are required') if code.strip.empty? || spec_code.strip.empty?
            return failure(reason: 'a local RSpec bundle is required') unless ENV['BUNDLE_GEMFILE'] && Gem.loaded_specs.key?('rspec-core')

            policy = settings[:review]
            timeout = policy[:spec_timeout_seconds]
            size = policy[:spec_output_bytes]
            return failure(reason: 'invalid spec limits') unless timeout.is_a?(Integer) && timeout.positive? && size.is_a?(Integer) && size.positive?

            Dir.mktmpdir('legion-eval') do |dir|
              Dir.mkdir(File.join(dir, 'spec'))
              Dir.mkdir(File.join(dir, 'tmp'))
              File.binwrite(File.join(dir, 'generated.rb'), code)
              File.binwrite(File.join(dir, '.rspec'), "--require ./generated.rb\n")
              File.binwrite(File.join(dir, 'spec', 'generated_spec.rb'), spec_code)
              status = execute(dir: dir, timeout: timeout, size: size)
              return failure(reason: "specs timed out after #{timeout}s") unless status

              report(dir: dir, status: status, size: size)
            end
          rescue IOError, SystemCallError, Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :run_specs)
            failure(reason: 'spec run could not produce a valid report')
          end

          private

          def execute(dir:, timeout:, size:)
            pid = ::Process.spawn(
              environment(dir: dir), RbConfig.ruby, Gem.bin_path('bundler', 'bundle'),
              'exec', 'rspec', '--format', 'json', '--out', 'tmp/rspec_results.json',
              '--format', 'progress', '--out', 'tmp/rspec_progress.txt',
              chdir: dir, pgroup: true, in: File::NULL, out: File::NULL, err: File::NULL,
              unsetenv_others: true, close_others: true, rlimit_fsize: size
            )
            waiter = ::Process.detach(pid)
            complete = waiter.join(timeout)
            waiter.value if complete
          ensure
            stop_suite(waiter: waiter) if waiter && !complete
          end

          # Kill the entire private group before reaping its leader. Only
          # terminating the Bundler process could leave running descendants.
          def stop_suite(waiter:)
            ::Process.kill('KILL', -waiter.pid)
          rescue Errno::ESRCH => e
            handle_exception(e, level: :warn, operation: :stop_spec_suite)
          ensure
            waiter.join
          end

          def environment(dir:)
            {
              'HOME' => dir, 'TMPDIR' => File.join(dir, 'tmp'), 'PATH' => "#{File.dirname(RbConfig.ruby)}:/usr/bin:/bin",
              'GEM_HOME' => Gem.dir, 'GEM_PATH' => Gem.path.join(File::PATH_SEPARATOR),
              'BUNDLE_GEMFILE' => ENV.fetch('BUNDLE_GEMFILE'), 'BUNDLE_LOCKFILE' => ENV.fetch('BUNDLE_LOCKFILE', nil),
              'BUNDLE_FROZEN' => 'true', 'BUNDLE_AUTO_INSTALL' => 'false', 'BUNDLE_IGNORE_CONFIG' => 'true',
              'BUNDLE_DISABLE_VERSION_CHECK' => 'true', 'LEGION_DNS_BOOTSTRAP' => 'false'
            }
          end

          def report(dir:, status:, size:)
            exit_code = status.exitstatus
            return failure(reason: 'spec process terminated') unless exit_code

            path = File.join(dir, 'tmp', 'rspec_results.json')
            return failure(reason: 'missing spec report', exit_code: exit_code) unless File.file?(path) && File.size(path).between?(1, size)

            result = json_load(File.binread(path, size))
            return failure(reason: 'invalid spec report', exit_code: exit_code) unless result.is_a?(Hash) && result[:summary].is_a?(Hash)

            passed = status.success? && verified?(result: result)
            { passed: passed, output: result[:summary_line].to_s, errors: passed ? '' : 'specs failed or no example passed', exit_code: exit_code }
          end

          def verified?(result:)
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

          def failure(reason:, exit_code: -1)
            { passed: false, output: '', errors: reason, exit_code: exit_code }
          end
        end
      end
    end
  end
end
