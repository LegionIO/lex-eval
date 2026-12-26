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
end
