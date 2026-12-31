# frozen_string_literal: true

require 'fileutils'
require 'openssl'
require 'securerandom'
require 'legion/json/helper'
require 'legion/logging'
require 'legion/extensions/eval/helpers/comparison_codec'
require 'legion/extensions/eval/settings'

module Legion
  module Extensions
    module Eval
      module Helpers
        # Private controller records. The execution boundary must deny child access.
        class ComparisonStore
          include Legion::JSON::Helper
          include Legion::Logging::Helper

          extend Legion::Settings::Helper

          def self.read_only(root:, bytes: nil, **)
            bytes = settings[:comparison][:record_bytes] if bytes.nil?
            Legion::Extensions::Eval::Helpers::ComparisonStore::ReadOnly.new(root: root, bytes: bytes)
          end

          class ReadOnly
            include Legion::JSON::Helper
            include Legion::Logging::Helper

            def initialize(root:, bytes:, **)
              @codec = Legion::Extensions::Eval::Helpers::ComparisonCodec
              @bytes = bytes
              validate_root!(root: root)
              @root = File.realpath(root)
              @key = read_key
            end

            def read(name:, **)
              bytes = read_bytes(name: name)
              envelope = json_load(bytes)
              valid_shape = envelope.is_a?(Hash) && envelope.keys.sort == %i[authentication id payload] &&
                            envelope[:payload].is_a?(Hash)
              @codec.reject!(reason: :invalid_native_record) unless valid_shape

              payload = envelope[:payload]
              encoded = @codec.encode(value: payload)
              expected = OpenSSL::HMAC.hexdigest('SHA256', @key, encoded)
              valid = envelope[:id] == Digest::SHA256.hexdigest(encoded) &&
                      envelope[:authentication].is_a?(String) &&
                      envelope[:authentication].bytesize == expected.bytesize &&
                      OpenSSL.fixed_length_secure_compare(envelope[:authentication], expected)
              @codec.reject!(reason: :invalid_native_record) unless valid

              { payload: payload, id: envelope[:id], record_sha256: Digest::SHA256.hexdigest(bytes), artifact: name }
            rescue Legion::JSON::ParseError => e
              handle_exception(e, level: :warn, operation: :read_only_comparison)
              @codec.reject!(reason: :invalid_native_record)
            end

            private

            def validate_root!(root:)
              @codec.reject!(reason: :comparison_root_required) unless root.is_a?(String) &&
                                                                       root.start_with?('/') && !root.include?("\0")
              stat = File.lstat(root)
              valid = stat.directory? && !stat.symlink? && stat.uid == ::Process.uid && stat.mode.nobits?(0o077)
              @codec.reject!(reason: :private_comparison_root_required) unless valid
            rescue Errno::ENOENT => e
              handle_exception(e, level: :warn, operation: :read_only_root)
              @codec.reject!(reason: :comparison_root_missing)
            end

            def read_key
              path = File.join(@root, '.authentication-key')
              stat = File.lstat(path)
              valid = stat.file? && !stat.symlink? && stat.nlink == 1 && stat.uid == ::Process.uid &&
                      (stat.mode & 0o7777) == 0o400
              @codec.reject!(reason: :invalid_comparison_key) unless valid
              File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
                key = file.read(@bytes + 1)
                @codec.reject!(reason: :invalid_comparison_key) unless key&.bytesize == 32
                key
              end
            rescue Errno::ENOENT => e
              handle_exception(e, level: :warn, operation: :read_only_key)
              @codec.reject!(reason: :comparison_key_missing)
            end

            def read_bytes(name:)
              @codec.reject!(reason: :invalid_record_name) unless name.is_a?(String) &&
                                                                  name.match?(/\A[.a-z0-9_-]+\z/)
              path = File.join(@root, name)
              stat = File.lstat(path)
              validate_file!(stat: stat)
              File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
                bytes = file.read(@bytes + 1)
                @codec.reject!(reason: :comparison_record_too_large) unless bytes && bytes.bytesize <= @bytes
                bytes
              end
            rescue Errno::ENOENT => e
              handle_exception(e, level: :warn, operation: :read_only_record)
              @codec.reject!(reason: :comparison_record_missing)
            end

            def validate_file!(stat:)
              return if stat.file? && !stat.symlink? && stat.nlink == 1 && stat.uid == ::Process.uid &&
                        stat.mode.nobits?(0o077)

              @codec.reject!(reason: :invalid_comparison_file)
            end
          end

          def initialize(root:, bytes:, **)
            @codec = Legion::Extensions::Eval::Helpers::ComparisonCodec
            @codec.reject!(reason: :comparison_root_required) unless root.is_a?(String) && root.start_with?('/') && !root.include?("\0")
            FileUtils.mkdir_p(root, mode: 0o700)
            stat = File.lstat(root)
            unless stat.directory? && !stat.symlink? && stat.uid == ::Process.uid && stat.mode.nobits?(0o077)
              @codec.reject!(reason: :private_comparison_root_required)
            end

            @root = File.realpath(root)
            @bytes = bytes
            @key = secret
          end

          def inspect
            "#<#{self.class.name} protected>"
          end

          def exists?(name:, **)
            File.exist?(File.join(@root, name)) || File.symlink?(File.join(@root, name))
          end

          def read(name:, **)
            return unless exists?(name: name)

            bytes = read_bytes(name: name)
            envelope = json_load(bytes)
            valid_shape = envelope.is_a?(Hash) && envelope.keys.sort == %i[authentication id payload] && envelope[:payload].is_a?(Hash)
            @codec.reject!(reason: :invalid_native_record) unless valid_shape
            payload = envelope[:payload]
            encoded = @codec.encode(value: payload)
            expected = OpenSSL::HMAC.hexdigest('SHA256', @key, encoded)
            valid = envelope[:id] == Digest::SHA256.hexdigest(encoded) && envelope[:authentication].is_a?(String) &&
                    envelope[:authentication].bytesize == expected.bytesize && OpenSSL.fixed_length_secure_compare(envelope[:authentication], expected)
            @codec.reject!(reason: :invalid_native_record) unless valid

            { payload: payload, id: envelope[:id], record_sha256: Digest::SHA256.hexdigest(bytes), artifact: name }
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :read_comparison)
            @codec.reject!(reason: :invalid_native_record)
          end

          def write(name:, payload:, **)
            @codec.reject!(reason: :invalid_record_name) unless name.is_a?(String) && name.match?(/\A[.a-z0-9_-]+\z/)
            encoded = @codec.encode(value: payload)
            if exists?(name: name)
              previous = read(name: name)
              @codec.reject!(reason: :immutable_record_conflict) unless @codec.encode(value: previous[:payload]) == encoded
              return previous
            end
            envelope = { id: Digest::SHA256.hexdigest(encoded), payload: payload,
                         authentication: OpenSSL::HMAC.hexdigest('SHA256', @key, encoded) }
            bytes = json_dump(envelope)
            @codec.reject!(reason: :comparison_record_too_large) if bytes.bytesize > @bytes
            File.open(File.join(@root, name), File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o400) do |file|
              file.write(bytes)
              file.flush
              file.fsync
            end
            read(name: name)
          end

          def synchronize(timeout: 30, **)
            File.open(File.join(@root, '.lock'), File::RDWR | File::CREAT | File::NOFOLLOW, 0o600) do |file|
              validate_file!(stat: file.stat)
              deadline = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + timeout
              locked = false
              until locked
                locked = file.flock(File::LOCK_EX | File::LOCK_NB)
                break if locked

                @codec.reject!(reason: :comparison_busy) if ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) >= deadline
                sleep 0.01
              end
              yield
            end
          end

          private

          def validate_file!(stat:)
            return if stat.file? && stat.nlink == 1 && stat.uid == ::Process.uid && stat.mode.nobits?(0o077)

            @codec.reject!(reason: :invalid_comparison_file)
          end

          def read_bytes(name:)
            @codec.reject!(reason: :invalid_record_name) unless name.match?(/\A[.a-z0-9_-]+\z/)
            File.open(File.join(@root, name), File::RDONLY | File::NOFOLLOW) do |file|
              validate_file!(stat: file.stat)
              bytes = file.read(@bytes + 1)
              @codec.reject!(reason: :comparison_record_too_large) unless bytes && bytes.bytesize <= @bytes
              bytes
            end
          end

          def secret
            name = '.authentication-key'
            unless exists?(name: name)
              File.open(File.join(@root, name), File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o400) do |file|
                file.write(SecureRandom.random_bytes(32))
                file.flush
                file.fsync
              end
            end
            key = read_bytes(name: name)
            @codec.reject!(reason: :invalid_comparison_key) unless key.bytesize == 32
            key
          end
        end
      end
    end
  end
end
