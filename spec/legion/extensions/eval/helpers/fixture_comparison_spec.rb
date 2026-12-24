# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Eval::Client, '#compare_fixtures' do
  let(:timer) do
    <<~RUBY
      RSpec.describe Example::Timer do
        it 'defaults to false' do
          actor = described_class.new
          expect(actor.enabled?).to be false
        end
      end
    RUBY
  end
  let(:settings) do
    <<~RUBY
      RSpec.describe 'fixture' do
        context 'with a directory' do
          before { allow(Legion::Settings).to receive(:dig).with(:agents, :directory).and_return('test') }
          it('reads') { expect(read).to eq('test') }
        end
      end
    RUBY
  end
  let(:original) { { 'spec/timer_spec.rb' => timer, 'spec/settings_spec.rb' => settings } }
  let(:corrected) do
    isolated = settings.sub(/before \{.+\}/, 'around { |e| Legion::Settings.with_overlay(agents: { directory: dir }) { e.run } }')
    { 'spec/timer_spec.rb' => timer.sub('described_class.new', 'described_class.allocate'), 'spec/settings_spec.rb' => isolated }
  end

  def compare(candidate:, reference: corrected)
    described_class.new.compare_fixtures(before: original, candidate: candidate, reference: reference)
  end

  it 'detects the known failure and grades the candidate without executing proposed source' do
    source = corrected.fetch('spec/timer_spec.rb')
    proposal = corrected.merge('spec/timer_spec.rb' => "raise 'inert source'\n#{source}")
    report = compare(candidate: proposal)
    expect(report).to include(success: true, verified: true, executed: false, method: 'static_fixture_checks')
    expect(report.dig(:before, :checks)).to include(inert_actors: false, isolated_settings: false)
    expect(report.dig(:reference, :passed)).to be(true)
    expect(report.dig(:candidate, :passed)).to be(false)
    expect(report.dig(:candidate, :source_digests)).not_to eq(report.dig(:reference, :source_digests))
  end

  it 'uses the same invariants for an independently written setting isolation' do
    fallback = 'before { allow(Legion::Settings).to receive(:dig).and_call_original }'
    alternate = settings.sub('context', "#{fallback}\n context")
    report = compare(candidate: corrected.merge('spec/settings_spec.rb' => alternate))
    expect(report.dig(:candidate, :passed)).to be(true)
    wrong_scope = settings.sub('context', "context('elsewhere') { #{fallback} }\n context")
    expect(compare(candidate: corrected.merge('spec/settings_spec.rb' => wrong_scope)).dig(:candidate, :checks, :isolated_settings)).to be(false)
  end

  it 'rejects unchanged actors, removed expectations, disabled examples, broken syntax and unrelated paths' do
    fixed = corrected.fetch('spec/timer_spec.rb')
    invalid = [timer, fixed.sub('expect(actor.enabled?).to be false', 'true'), fixed.sub('it ', 'xit '), "if false\n#{fixed}\nend", 'def missing(']
    invalid.each do |text|
      expect(compare(candidate: corrected.merge('spec/timer_spec.rb' => text)).dig(:candidate, :passed)).to be(false)
    end
    expect(compare(candidate: corrected.merge('unrelated.rb' => 'true')).dig(:candidate, :checks, :scope)).to be(false)
  end

  it 'does not establish an independent control if the original case or reference is invalid' do
    expect(compare(candidate: corrected, reference: original)[:verified]).to be(false)
    expect(described_class.new.compare_fixtures(before: {}, candidate: {}, reference: {})).to include(success: false)
  end
end
