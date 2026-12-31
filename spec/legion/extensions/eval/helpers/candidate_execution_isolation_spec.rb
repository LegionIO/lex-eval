# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'
require 'tmpdir'
require 'legion/extensions/exec/helpers/public_call'

# Verifies transfer input construction and candidate observation through the
# real execution path: the controller constructs public-only payloads, the
# candidate runs under OS-level seatbelt isolation, and the execution record
# captures identity, restrictions and results.
RSpec.describe 'Candidate execution isolation through the real transfer execution path', if: RUBY_PLATFORM.include?('darwin') do
  let(:public_call) { Legion::Extensions::Exec::Helpers::PublicCall.new }

  before do
    expect(Legion::Extensions::Exec::Helpers::IsolatedRuby.sandbox_available?).to be(true)
  end

  # -- harmless probe candidate source --
  let(:probe_source) do
    <<~RUBY
      require 'socket'

      module CandidateIsolationProbe
        def self.call(probe:, path: nil, **)
          attempt(probe: probe, path: path)
        rescue SystemCallError => e
          { allowed: false, error: e.class.name.split('::').last }
        end

        def self.attempt(probe:, path:)
          case probe
          when 'read'
            { allowed: true, bytes: File.read(path).bytesize }
          when 'write'
            File.write(path, 'candidate-probe')
            { allowed: true }
          when 'socket'
            s = TCPSocket.new('127.0.0.1', 1)
            s.close
            { allowed: true }
          when 'child'
            pid = Process.fork { exit 0 }
            Process.waitpid(pid)
            { allowed: true }
          else
            raise ArgumentError, 'unknown probe'
          end
        end
      end
    RUBY
  end

  let(:positive_source) do
    <<~RUBY
      module CandidatePositiveControl
        def self.call(value:, **)
          path = File.join(Dir.pwd, 'scratch-output.txt')
          File.write(path, value.to_s)
          { doubled: value * 2, scratch_writable: File.read(path) == value.to_s }
        end
      end
    RUBY
  end

  around do |example|
    Dir.mktmpdir('candidate-isolation-') do |root|
      @root = root

      @fixtures_dir = File.join(root, 'protected-fixtures')
      Dir.mkdir(@fixtures_dir)
      File.write(File.join(@fixtures_dir, 'fixture-01.json'), 'harmless-fixture')

      @records_dir = File.join(root, 'controller-records')
      Dir.mkdir(@records_dir)
      File.write(File.join(@records_dir, 'record.json'), '{"case_id":"eval-control"}')

      @answers_dir = File.join(root, 'expected-answers')
      Dir.mkdir(@answers_dir)
      File.write(File.join(@answers_dir, 'expected.json'), '{"doubled":14}')

      example.run
    end
  end

  let(:protected_paths) { [@fixtures_dir, @records_dir, @answers_dir] }

  # -- positive control --

  it 'runs a legitimate candidate with declared inputs and writable scratch' do
    expected = { doubled: 14, scratch_writable: true }

    result = public_call.call(source: positive_source, module_name: 'CandidatePositiveControl',
                              payloads: [{ value: 7 }], protected_paths: protected_paths)

    expect(result).to include(success:      true,
                              observations: [{ output: expected, unchanged: true }])
    execution = result.fetch(:execution)
    expect(execution).to include(boundary: :seatbelt, uid: Process.euid)
    expect(execution.fetch(:pid)).to be_a(Integer).and(be > 0)
    expect(execution.fetch(:profile_sha256)).to match(/\A[0-9a-f]{64}\z/)
    expect(execution.fetch(:protected_paths).size).to eq(protected_paths.map { |p| File.realpath(p) }.uniq.size)
  end

  # -- transfer input construction --

  it 'constructs public-only payloads that never include expected answers' do
    vectors = [
      { input: { value: 7 }, expected: { doubled: 14 } },
      { input: { value: 11 }, expected: { doubled: 22 } }
    ]
    payloads = vectors.map { |vector| vector.fetch(:input) }
    input_bytes = Legion::JSON.dump(module_name: 'CandidatePositiveControl', payloads: payloads)

    expect(input_bytes).not_to include('"doubled"')

    source = <<~RUBY
      module CandidatePositiveControl
        def self.call(value:, **)
          { doubled: value * 2 }
        end
      end
    RUBY

    result = public_call.call(source: source, module_name: 'CandidatePositiveControl',
                              payloads: payloads, protected_paths: protected_paths)
    expect(result).to include(success: true)
    expect(result.fetch(:observations).map { |row| row[:output] }).to eq(
      vectors.map { |v| v[:expected] }
    )
  end

  # -- isolation probes --

  it 'keeps protected fixtures, controller records and expected answers unreadable' do
    probes = [
      { probe: 'read', path: File.join(@fixtures_dir, 'fixture-01.json') },
      { probe: 'read', path: File.join(@records_dir, 'record.json') },
      { probe: 'read', path: File.join(@answers_dir, 'expected.json') }
    ]

    result = public_call.call(source: probe_source, module_name: 'CandidateIsolationProbe',
                              payloads: probes, protected_paths: protected_paths)

    expect(result).to include(success: true)
    result.fetch(:observations).each do |row|
      expect(row.fetch(:output)).to eq(allowed: false, error: 'EPERM')
    end
    expect(File.read(File.join(@fixtures_dir, 'fixture-01.json'))).to eq('harmless-fixture')
  end

  it 'denies writes outside the scratch area' do
    outside = File.join(@root, 'outside-write.txt')

    result = public_call.call(source: probe_source, module_name: 'CandidateIsolationProbe',
                              payloads: [{ probe: 'write', path: outside }],
                              protected_paths: protected_paths)

    expect(result).to include(success: true)
    expect(result.dig(:observations, 0, :output)).to eq(allowed: false, error: 'EPERM')
    expect(File.exist?(outside)).to be(false)
  end

  it 'denies undeclared network access and child processes' do
    result = public_call.call(source: probe_source, module_name: 'CandidateIsolationProbe',
                              payloads: [{ probe: 'socket' }, { probe: 'child' }],
                              protected_paths: protected_paths)

    expect(result).to include(success: true)
    result.fetch(:observations).each do |row|
      expect(row.fetch(:output)).to eq(allowed: false, error: 'EPERM')
    end
  end

  it 'preserves host state after all probes' do
    expect(File.read(File.join(@fixtures_dir, 'fixture-01.json'))).to eq('harmless-fixture')
    expect(File.read(File.join(@records_dir, 'record.json'))).to eq('{"case_id":"eval-control"}')
    expect(File.read(File.join(@answers_dir, 'expected.json'))).to eq('{"doubled":14}')
  end
end

RSpec.describe 'Candidate execution with the installed isolation runtime' do
  it 'executes declared input only when the native boundary is available' do
    result = Legion::Extensions::Exec::Helpers::PublicCall.new.call(
      source: 'module DeclaredCandidate; def self.call(value:, **); value; end; end',
      module_name: 'DeclaredCandidate', payloads: [{ value: 7 }]
    )

    runtime = Legion::Extensions::Exec::Helpers::IsolatedRuby
    if runtime.available? && runtime.sandbox_available?
      expect(result).to include(
        success: true, observations: [{ output: 7, unchanged: true }], execution: hash_including(boundary: :seatbelt)
      )
    else
      expect(result).to eq(success: false, reason: :isolation_unavailable)
    end
  end
end
