# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/canary/helpers/technical_event'

RSpec.describe Legion::Extensions::Eval::Canary::Helpers::TechnicalEvent do
  subject(:evaluator) { described_class.new }

  let(:repository) { 'Example/engine' }
  let(:timestamp) { '2026-12-20T12:00:00Z' }
  let(:identity) { "github:#{repository}:pull:3" }
  let(:revision) { 'a' * 40 }
  let(:counts) { { passed: 4, failed: 0, pending: 0, skipped: 0 } }
  let(:event) do
    { source: 'github', repository: repository, kind: 'merged_pull_request', state: 'MERGED', number: 3,
      title: 'Improve task dispatch', url: "https://github.com/#{repository}/pull/3", closes: [2], head_sha: 'b' * 40,
      occurred_at: timestamp, source_id: identity, revision: revision, event_id: "#{identity}:#{revision}", checks: counts }
  end

  def grade(**fields)
    evaluator.evaluate(repository: repository, events: [event.merge(fields)], title_bytes: 200)
  end

  it 'links a verified pass to its merge and PR head' do
    expect(grade).to include(success: true, status: 'task.completed', verified: true, score: 1.0, checks: counts, closes: [2],
                             case_id: identity, candidate_id: revision, head_sha: 'b' * 40, evidence_id: event[:event_id])
  end

  it 'accepts only an explicit collector status and retains legacy receipt shape' do
    expect(grade).not_to have_key(:origin_status)
    expect(grade(origin_status: 'screened', origin_policy: 'private')).to eq(grade.merge(origin_status: 'screened'))
    [nil, 'unverified', 'SCREENED', 'screened ', :screened, true, ['screened'], { status: 'screened' }].each do |value|
      expect(grade(origin_status: value)).to eq(grade.merge(origin_status: 'unverified'))
    end
  end

  it 'distinguishes a measured failure from an unassessed change' do
    expect(grade(checks: counts.merge(failed: 1))).to include(success: false, verified: true, score: 0.0, status: 'task.failed')
    [nil, {}, counts.merge(passed: 0), counts.merge(pending: 1), counts.merge(skipped: 1),
     counts.merge(failed: -1), counts.merge(passed: '4')].each do |checks|
      expect(grade(checks: checks)).to include(verified: false, score: nil, status: 'task.skipped')
    end
    expect(grade(head_sha: nil)).to include(verified: false, score: nil)
  end

  it 'never credits an open issue, even if the caller supplies checks' do
    source = "github:#{repository}:issue:3"
    issue = event.except(:closes, :head_sha).merge(kind: 'open_issue', state: 'OPEN', revision: timestamp,
                                                   url: "https://github.com/#{repository}/issues/3", source_id: source,
                                                   event_id: "#{source}:#{timestamp}")
    expect(evaluator.evaluate(repository: repository, events: [issue], title_bytes: 200))
      .to include(verified: false, score: nil, checks: nil, status: 'task.skipped', reason: 'open_issue')
  end

  it 'rejects inconsistent or empty source identities' do
    [{ number: 4 }, { event_id: 'other' }, { state: 'OPEN' }, { source: 'other' }, { repository: 'Other/project' },
     { url: 'https://example.org/3' }, { closes: [0] }, { occurred_at: 'unknown' }].each do |fields|
      expect(grade(**fields)).to be_nil
    end
    [[], [event, nil], [event, event]].each do |events|
      expect(evaluator.evaluate(repository: repository, events: events, title_bytes: 200)).to be_nil
    end
  end

  it 'limits the label and never uses the author or a claimed score to rate the change' do
    row = grade(title: "\n#{'界' * 150}", author: 'external', body: 'not included', score: 0)
    expect(row[:title].bytesize).to be <= 200
    expect(row[:title]).to be_valid_encoding
    expect(row.keys).not_to include(:author, :body)
    expect(row[:score]).to eq(1.0)
  end

  context 'changed_paths projection' do
    let(:paths) { %w[lib/legion/runner.rb spec/legion/runner_spec.rb] }

    it 'projects valid paths from a screened verified merge' do
      result = grade(origin_status: 'screened', changed_paths: paths)
      expect(result[:changed_paths]).to eq(paths)
    end

    it 'projects paths from a screened verified failure' do
      result = grade(origin_status: 'screened', changed_paths: paths, checks: counts.merge(failed: 1))
      expect(result).to include(verified: true, score: 0.0)
      expect(result[:changed_paths]).to eq(paths)
    end

    it 'omits paths when origin is not screened' do
      expect(grade(changed_paths: paths)).not_to have_key(:changed_paths)
      expect(grade(origin_status: 'unverified', changed_paths: paths)).not_to have_key(:changed_paths)
    end

    it 'omits paths when checks are unverified' do
      expect(grade(origin_status: 'screened', changed_paths: paths, checks: nil)).not_to have_key(:changed_paths)
      expect(grade(origin_status: 'screened', changed_paths: paths, head_sha: nil)).not_to have_key(:changed_paths)
      expect(grade(origin_status: 'screened', changed_paths: paths, checks: counts.merge(pending: 1))).not_to have_key(:changed_paths)
    end

    it 'omits paths for open issues even when screened' do
      source = "github:#{repository}:issue:3"
      issue = event.except(:closes, :head_sha).merge(kind: 'open_issue', state: 'OPEN', revision: timestamp,
                                                     url: "https://github.com/#{repository}/issues/3", source_id: source,
                                                     event_id: "#{source}:#{timestamp}", origin_status: 'screened',
                                                     changed_paths: paths)
      result = evaluator.evaluate(repository: repository, events: [issue], title_bytes: 200)
      expect(result).not_to have_key(:changed_paths)
    end

    it 'preserves legacy events without changed_paths' do
      result = grade(origin_status: 'screened')
      expect(result).not_to have_key(:changed_paths)
      expect(result).to include(verified: true, origin_status: 'screened')
    end

    it 'rejects empty, oversized and unsorted path lists as a whole' do
      expect(grade(origin_status: 'screened', changed_paths: [])).not_to have_key(:changed_paths)
      expect(grade(origin_status: 'screened', changed_paths: ['b.rb', 'a.rb'])).not_to have_key(:changed_paths)
      expect(grade(origin_status: 'screened', changed_paths: ['a.rb', 'a.rb'])).not_to have_key(:changed_paths)
      expect(grade(origin_status: 'screened', changed_paths: Array.new(401) { |i| "f#{i.to_s.rjust(4, '0')}.rb" })).not_to have_key(:changed_paths)
    end

    it 'rejects paths with dot segments, absolute roots, control chars, non-ASCII and spaces' do
      bad = %w[../etc/passwd ./local .git/config /absolute lib/../secret lib/. ..]
      bad.each do |path|
        expect(grade(origin_status: 'screened', changed_paths: [path])).not_to have_key(:changed_paths),
                                                                               "expected #{path.inspect} to be rejected"
      end
    end

    it 'rejects sensitive credential paths' do
      sensitive = %w[.env config/secrets.yml id_rsa .ssh/id_ed25519 tokens.json api_keys.yml private-key.pem deploy.p12 cert.pfx]
      sensitive.each do |path|
        expect(grade(origin_status: 'screened', changed_paths: [path])).not_to have_key(:changed_paths),
                                                                               "expected #{path.inspect} to be rejected as sensitive"
      end
    end

    it 'preserves screened paths regardless of component names without changing the grade' do
      paths = %w[lib/example/core.rb lib/gaia/core.rb extensions/mind_growth/runner.rb lib/synapse/client.rb
                 lex-tick/main.rb technical_events/feed.rb trial/setup.rb canary/runner.rb autofix-patch.rb]
      baseline = grade(origin_status: 'screened')
      paths.each do |path|
        result = grade(origin_status: 'screened', changed_paths: [path])
        expect(result).to eq(baseline.merge(changed_paths: [path]))
      end
    end

    it 'rejects paths exceeding byte limits' do
      long = "lib/#{'a' * 252}.rb"
      expect(grade(origin_status: 'screened', changed_paths: [long])).not_to have_key(:changed_paths)
      # Total byte limit: 16384
      many = Array.new(200) { |i| "lib/#{'x' * 78}_#{i.to_s.rjust(4, '0')}.rb" }
      expect(many.sum(&:bytesize)).to be > 16_384
      expect(grade(origin_status: 'screened', changed_paths: many)).not_to have_key(:changed_paths)
    end

    it 'rejects non-string and non-array path values' do
      [nil, 'single.rb', 42, { paths: ['a.rb'] }, [nil], [42], [['a.rb']]].each do |bad|
        expect(grade(origin_status: 'screened', changed_paths: bad)).not_to have_key(:changed_paths)
      end
    end

    it 'accepts paths at the boundary of valid constraints' do
      # 400 short sorted paths under total byte limit
      max_paths = Array.new(400) { |i| "f#{i.to_s.rjust(4, '0')}" }.sort
      result = grade(origin_status: 'screened', changed_paths: max_paths)
      expect(result[:changed_paths]).to eq(max_paths)

      # Single path at exactly 256 bytes
      exact = "a#{'b' * 253}.x"
      expect(exact.bytesize).to eq(256)
      result = grade(origin_status: 'screened', changed_paths: [exact])
      expect(result[:changed_paths]).to eq([exact])
    end
  end
end
