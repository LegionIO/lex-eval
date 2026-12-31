# frozen_string_literal: true

require 'tmpdir'
require 'legion/data'

RSpec.shared_context 'with the native technical task store' do
  around do |example|
    raise 'technical specs require an unselected shared Data store' if Legion::Data.connected?

    Dir.mktmpdir('eval-technical-tasks-') do |directory|
      previous = Legion::Settings[:data]
      Legion::Settings.loader.settings[:data] = previous.merge(
        adapter: 'sqlite', connected: false, tenant_id: 'local', log: false, query_log: false,
        replicas: [], read_replica_url: nil, readonly: false,
        creds: previous[:creds].merge(database: File.join(directory, 'tasks.sqlite3')),
        models: previous[:models].merge(autoload: true, loaded: false),
        migrations: previous[:migrations].merge(auto_migrate: true, ran: false),
        cache: previous[:cache].merge(static_cache: false, auto_enable: false), local: previous[:local].merge(enabled: false)
      )
      begin
        Legion::Data.setup_global
        Legion::Settings.with_overlay(extensions: { eval: { canary: { enabled: true } } }) do
          example.run
        end
      ensure
        Legion::Data.shutdown
        Legion::Settings.loader.settings[:data] = previous
      end
    end
  end
end
