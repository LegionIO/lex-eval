# frozen_string_literal: true

require 'tmpdir'
require 'legion/data/local'

RSpec.shared_context 'with the selected native annotation store' do
  around do |example|
    raise 'annotation specs require an unselected Local store' if Legion::Data::Local.connected?

    Dir.mktmpdir('eval-annotations-') do |directory|
      Legion::Settings.with_overlay(data: { log: false, local: { query_log: false, migrations: { auto_migrate: true } } }) do
        Legion::Data::Local.setup(database: File.join(directory, 'annotations.sqlite3'))
        Legion::Extensions::Eval::Helpers::AnnotationSchema.create_tables
        example.run
      ensure
        Legion::Data::Local.shutdown
      end
    end
  end
end
