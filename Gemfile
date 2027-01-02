# frozen_string_literal: true

source 'https://rubygems.org'
gemspec

group :development do
  gem 'legionio', '= 1.9.52', require: false
  gem 'lex-llm-vllm', '= 0.4.9'
  gem 'rspec', '~> 3.0'
  gem 'rubocop', '~> 1.0'
  gem 'rubocop-legion', '~> 0.1'
  gem 'sequel', '~> 5.0'
  gem 'sqlite3', force_ruby_platform: RUBY_VERSION.start_with?('4.1.') && RUBY_PATCHLEVEL.negative?
  developer_path = File.expand_path('.ci-dependencies/lex-developer', __dir__)
  native_developer = File.directory?(developer_path) && File.file?(File.join(developer_path, 'lex-developer.gemspec'))
  gem 'lex-developer', path: developer_path if native_developer
  github_path = File.expand_path('.ci-dependencies/lex-github', __dir__)
  gem 'lex-github', path: github_path if File.directory?(github_path) && File.file?(File.join(github_path, 'lex-github.gemspec'))
  core_path = File.expand_path('.ci-dependencies/legion-llm', __dir__)
  if File.directory?(core_path) && File.file?(File.join(core_path, 'legion-llm.gemspec'))
    gem 'legion-llm', path: core_path
  else
    gem 'legion-llm', '= 0.16.41'
  end
  exec_path = File.expand_path('.ci-dependencies/lex-exec', __dir__)
  if File.directory?(exec_path) && File.file?(File.join(exec_path, 'lex-exec.gemspec'))
    gem 'lex-exec', path: exec_path
  else
    gem 'lex-exec', native_developer ? '= 0.1.27' : '= 0.1.25'
  end
end
