# frozen_string_literal: true

source 'https://rubygems.org'
gemspec

group :development do
  gem 'lex-llm-vllm', '= 0.4.9'
  gem 'rspec', '~> 3.0'
  gem 'rubocop', '~> 1.0'
  gem 'rubocop-legion', '~> 0.1'
  gem 'sequel', '~> 5.0'
  gem 'sqlite3', force_ruby_platform: RUBY_VERSION.start_with?('4.1.') && RUBY_PATCHLEVEL.negative?
  core_path = File.expand_path('.ci-dependencies/legion-llm', __dir__)
  if File.file?(File.join(core_path, 'legion-llm.gemspec'))
    gem 'legion-llm', path: core_path
  else
    gem 'legion-llm', '= 0.16.41'
  end
  exec_path = File.expand_path('.ci-dependencies/lex-exec', __dir__)
  exec_path = File.expand_path('../lex-exec', __dir__) unless File.file?(File.join(exec_path, 'lex-exec.gemspec'))
  if File.directory?(exec_path) && File.file?(File.join(exec_path, 'lex-exec.gemspec'))
    gem 'lex-exec', path: exec_path
  else
    gem 'lex-exec', '>= 0.1.25'
  end
end
