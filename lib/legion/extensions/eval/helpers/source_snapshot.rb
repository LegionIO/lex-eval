# frozen_string_literal: true

require 'digest/sha2'
require 'fileutils'
require 'legion/json'
require 'legion/logging'

module Legion
  module Extensions
    module Eval
      module Helpers
        # The calling operation supplies these checksum-approved source bytes.
        # No source is loaded or added to the controller's load path. An
        # optional source_root adds the owning gem's checkout lib to the child
        # load path so staged cross-gem sources can require their siblings;
        # pinned bytes are still the only staged or digested sources.
        class SourceSnapshot
          include Legion::JSON::Helper
          include Legion::Logging::Helper

          def initialize(snapshot:, **)
            unless snapshot.is_a?(Hash) && (snapshot.keys - %i[target_path readonly_sources setup child_settings source_root]).empty?
              raise ArgumentError, 'invalid trusted source snapshot'
            end

            @target_path = canonical_path(path: snapshot[:target_path])
            contexts = snapshot.fetch(:readonly_sources, {})
            raise ArgumentError, 'invalid readonly source map' unless contexts.is_a?(Hash)

            @sources = contexts.each_with_object({}) do |(path, entry), sources|
              canonical = canonical_path(path: path)
              raise ArgumentError, 'colliding source snapshot paths' if canonical == @target_path || sources.key?(canonical)

              sources[canonical] = verified_source(entry: entry)
            end.freeze
            @setup = verified_source(entry: snapshot[:setup]) unless snapshot[:setup].nil?
            @source_root = verified_source_root(snapshot[:source_root]) unless snapshot[:source_root].nil?
            return unless snapshot.key?(:child_settings)

            raise ArgumentError, 'invalid snapshot child settings' unless snapshot[:child_settings].is_a?(Hash)

            @child_settings_json = json_dump(snapshot[:child_settings]).freeze
          end

          def stage(dir:, code:, **)
            @sources.merge(@target_path => code).each do |path, source|
              destination = File.join(dir, path)
              FileUtils.mkdir_p(File.dirname(destination))
              File.binwrite(destination, source)
              File.chmod(0o400, destination)
            end
            File.binwrite(File.join(dir, 'snapshot_setup.rb'), @setup) if @setup
            File.binwrite(File.join(dir, 'generated.rb'), loader)
          end

          # The staged lib shadows the source root: candidate bytes win while
          # the root supplies the staged sources' sibling dependencies only.
          def lib_paths(dir:, **)
            paths = [File.realpath(File.join(dir, 'lib'))]
            paths << @source_root if @source_root
            paths
          end

          def digests(dir:, **)
            paths = (@sources.keys + [@target_path]).sort
            { code_sha256:     checksum(dir: dir, path: @target_path),
              source_snapshot: {
                target_path:    @target_path,
                source_digests: paths.to_h { |path| [path, checksum(dir: dir, path: path)] },
                setup_sha256:   @setup && checksum(dir: dir, path: 'snapshot_setup.rb'),
                loader_sha256:  checksum(dir: dir, path: 'generated.rb')
              } }
          end

          private

          def canonical_path(path:)
            value = path.to_s if path.is_a?(String) || path.is_a?(Symbol)
            raise ArgumentError, 'invalid canonical source path' unless value&.match?(%r{\Alib/(?:[a-z0-9_-]+/)*[a-z0-9_-]+\.rb\z})

            value.dup.freeze
          end

          def verified_source(entry:)
            raise ArgumentError, 'invalid approved source entry' unless entry in { source: String, sha256: String, **nil }

            source, sha256 = entry.values_at(:source, :sha256)
            unless source.valid_encoding? && !source.include?("\0") && sha256.match?(/\A[0-9a-f]{64}\z/) &&
                   Digest::SHA256.hexdigest(source) == sha256
              raise ArgumentError, 'approved source checksum mismatch'
            end

            source.dup.freeze
          end

          def verified_source_root(value)
            raise ArgumentError, 'invalid snapshot source root' unless value.is_a?(String) && !value.empty? && !value.include?("\0")

            root = File.realpath(value)
            lib = File.join(root, 'lib')
            raise ArgumentError, 'snapshot source root must contain a lib directory' unless File.directory?(lib)

            File.realpath(lib).freeze
          rescue Errno::ENOENT, Errno::ENOTDIR => e
            raise ArgumentError, "invalid snapshot source root: #{e.message}"
          end

          def checksum(dir:, path:)
            expected = File.join(File.realpath(dir), path)
            raise IOError, 'staged source identity changed' unless File.file?(expected) && File.realpath(expected) == expected

            Digest::SHA256.file(expected).hexdigest
          end

          def loader
            paths = (@sources.keys + [@target_path]).sort
            features = paths.to_h { |path| [path.delete_prefix('lib/').delete_suffix('.rb'), path] }
            lines = [
              "snapshot_features = #{features.inspect}",
              "snapshot_preloaded = -> { $LOADED_FEATURES.any? { |loaded| snapshot_features.any? { |feature, _| loaded.end_with?('/' + feature + '.rb') } } }",
              "raise 'source snapshot already loaded' if snapshot_preloaded.call"
            ]
            if @child_settings_json
              lines << "require 'legion/settings'"
              lines << "Legion::Settings.get.load_module_settings(Legion::JSON.load(#{@child_settings_json.dump}))"
            end
            lines << "require File.expand_path('snapshot_setup.rb', __dir__)" if @setup
            lines.push(
              "raise 'setup preloaded a source snapshot' if snapshot_preloaded.call",
              "require #{@target_path.delete_prefix('lib/').delete_suffix('.rb').inspect}",
              'snapshot_features.each do |feature, relative|',
              "  loaded = $LOADED_FEATURES.select { |path| path.end_with?('/' + feature + '.rb') }",
              '  next if loaded.empty?',
              '  expected = File.realpath(File.join(__dir__, relative))',
              "  raise 'noncanonical source snapshot load' unless loaded.size == 1 && File.realpath(loaded.first) == expected",
              'end'
            )
            "#{lines.join("\n")}\n"
          end
        end
      end
    end
  end
end
