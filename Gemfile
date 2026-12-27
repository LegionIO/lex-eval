# frozen_string_literal: true

source 'https://rubygems.org'
gemspec

group :development do
  gem 'rspec', '~> 3.0'
  gem 'rubocop', '~> 1.0'
  gem 'rubocop-legion', '~> 0.1'
  gem 'sequel', '~> 5.0'
  gem 'sqlite3', force_ruby_platform: RUBY_VERSION.start_with?('4.1.') && RUBY_PATCHLEVEL.negative?
  exec_path = File.expand_path('.ci-dependencies/lex-exec', __dir__)
  exec_path = File.expand_path('../lex-exec', __dir__) unless File.file?(File.join(exec_path, 'lex-exec.gemspec'))
  if File.directory?(exec_path) && File.file?(File.join(exec_path, 'lex-exec.gemspec'))
    gem 'lex-exec', path: exec_path
  else
    gem 'lex-exec', '>= 0.1.19'
  end
end
