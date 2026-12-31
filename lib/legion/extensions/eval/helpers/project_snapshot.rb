# frozen_string_literal: true

require 'digest/sha2'
require 'fileutils'
require 'pathname'
require 'tmpdir'
require 'legion/json/helper'
require 'legion/logging'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Approved local source bytes are never loaded in the controller.
        class ProjectSnapshot
          include Legion::Logging::Helper
          include Legion::JSON::Helper

          IGNORED = %w[.git .bundle .rspec_status .rubocop_cache .DS_Store tmp coverage].freeze

          attr_reader :path, :input_pins, :files_sha256, :project_sha256, :spec_sha256, :sources

          def initialize(path:, sources:, roots:, limits:, **)
            raise ArgumentError, 'an approved project directory is required' unless path.is_a?(String) && File.directory?(path) && !File.symlink?(path)

            @path = File.realpath(path).freeze
            approved = Array(roots).any? { |root| root.is_a?(String) && File.directory?(root) && File.realpath(root) == @path }
            raise ArgumentError, 'project is outside the declared operation scope' unless approved

            @limits = limits
            @original = capture(directory: @path)
            raise ArgumentError, 'a frozen project bundle and specs are required' unless required_files?

            @sources = replacements(sources: sources)
            @candidate = @original.merge(@sources).freeze
            raise ArgumentError, 'candidate project exceeds the byte bound' if @candidate.values.sum(&:bytesize) > @limits.fetch(:project_input_bytes)

            @input_pins = fingerprints(files: @original).freeze
            @files_sha256 = @sources.to_h { |name, bytes| [File.join(@path, name), sha(bytes: bytes)] }.freeze
            @project_sha256 = sha(bytes: json_dump(fingerprints(files: @candidate)))
            specs = @original.select { |name, _| name.start_with?('spec/') || %w[.rspec .rubocop.yml Gemfile Gemfile.lock].include?(name) }
            @spec_sha256 = sha(bytes: json_dump(fingerprints(files: specs)))
          end

          def current?(**)
            fingerprints(files: capture(directory: @path)) == @input_pins
          end

          def stage(**)
            Dir.mktmpdir('legion-eval-project-') do |directory|
              @candidate.each do |name, bytes|
                target = File.join(directory, name)
                FileUtils.mkdir_p(File.dirname(target))
                File.binwrite(target, bytes)
                File.chmod(0o400, target)
              end
              yield directory
            end
          end

          def staged_current?(directory:, **)
            fingerprints(files: capture(directory: directory)) == fingerprints(files: @candidate)
          end

          def sibling_sources(except:, **)
            @candidate.select { |name, _| name.start_with?('lib/') && name.end_with?('.rb') && name != except }
          end

          def capture(directory:, **)
            files = {}
            Dir.glob('**/*', File::FNM_DOTMATCH, base: directory).sort.each do |name|
              parts = name.split('/')
              next if ignored?(parts: parts)

              entry = File.join(directory, name)
              stat = File.lstat(entry)
              validate_entry!(stat: stat, parts: parts)
              next if stat.directory?

              remaining = @limits.fetch(:project_input_bytes) - files.values.sum(&:bytesize)
              files[name] = File.open(entry, File::RDONLY | File::NOFOLLOW) { |file| file.binmode.read(remaining + 1) || '' }.freeze
              raise ArgumentError, 'project exceeds the file bound' if files.size > @limits.fetch(:project_file_limit)
              raise ArgumentError, 'project exceeds the byte bound' if files.values.sum(&:bytesize) > @limits.fetch(:project_input_bytes)
            end
            files.freeze
          end

          def ignored?(parts:, **)
            parts.any? { |part| IGNORED.include?(part) || part == '.' || part == '..' }
          end

          def validate_entry!(stat:, parts:, **)
            raise ArgumentError, 'project links and special files are not supported' if stat.symlink? || (!stat.file? && !stat.directory?)
            raise ArgumentError, 'private environment files are not verification inputs' if parts.any? { |part| part == '.env' || part.start_with?('.env.') }
            raise ArgumentError, 'project hard links are not supported' if stat.file? && stat.nlink != 1
          end

          def required_files?
            %w[Gemfile Gemfile.lock].all? { |name| @original.key?(name) } &&
              @original.keys.any? { |name| name.start_with?('spec/') && name.end_with?('_spec.rb') }
          end

          def replacements(sources:, **)
            raise ArgumentError, 'nonempty candidate sources are required' unless sources.is_a?(Hash) && !sources.empty?

            sources.each_with_object({}) do |(name, bytes), result|
              raise ArgumentError, 'invalid candidate source' unless name.is_a?(String) && bytes.is_a?(String) && !bytes.strip.empty? && !bytes.include?("\0")
              raise ArgumentError, 'invalid candidate path' if name.split('/').include?('..') || name.include?("\0")

              relative = Pathname.new(File.expand_path(name, @path)).relative_path_from(Pathname.new(@path)).to_s
              unless relative.start_with?('lib/') && relative.end_with?('.rb') && @original.key?(relative) && !result.key?(relative)
                raise ArgumentError, 'candidate must replace a unique existing library file'
              end

              result[relative] = bytes.dup.freeze
            end.freeze
          end

          def fingerprints(files:, **)
            files.sort.to_h.transform_values { |bytes| sha(bytes: bytes) }
          end

          def sha(bytes:, **)
            Digest::SHA256.hexdigest(bytes).freeze
          end
        end
      end
    end
  end
end
