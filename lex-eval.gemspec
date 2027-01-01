# frozen_string_literal: true

require File.expand_path('lib/legion/extensions/eval/version', __dir__)

Gem::Specification.new do |spec|
  spec.name          = 'lex-eval'
  spec.version       = Legion::Extensions::Eval::VERSION
  spec.authors       = ['Matthew Iverson']
  spec.email         = ['matt@iverson.io']

  spec.summary       = 'LLM output evaluation framework for LegionIO'
  spec.description   = 'Provides LLM-as-judge and code-based evaluators for scoring LLM outputs, ' \
                       'with built-in templates for hallucination, relevance, and toxicity detection.'
  spec.homepage      = 'https://github.com/LegionIO/lex-eval'
  spec.license       = 'MIT'
  spec.required_ruby_version = '>= 3.4'

  spec.files         = Dir['lib/**/*', 'LICENSE', 'README.md']
  spec.require_paths = ['lib']
  spec.metadata['rubygems_mfa_required'] = 'true'

  spec.add_dependency 'legion-cache',     '>= 1.3.11'
  spec.add_dependency 'legion-crypt',     '>= 1.4.9'
  # Canary technical-findings also requires the host lex-tasker persistence
  # revision documented in README; it is not a standalone gem dependency.
  spec.add_dependency 'legion-data',      '>= 1.11.26'
  spec.add_dependency 'legion-json',      '>= 1.2.1'
  spec.add_dependency 'legion-logging',   '>= 1.5.0'
  spec.add_dependency 'legion-settings',  '>= 1.4.5'
  spec.add_dependency 'legion-transport', '>= 1.3.9'
end
