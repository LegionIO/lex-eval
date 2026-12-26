# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/eval/canary/helpers/technical_event'

RSpec.describe Legion::Extensions::Eval::Canary::Helpers::TechnicalEvent, 'historical evidence' do
  subject(:evaluator) { described_class.new }

  let(:repository) { 'Example/engine' }
  let(:commit) { 'a' * 40 }
  let(:revision) { 'b' * 40 }
  let(:source_id) { "github:#{repository}:pull:3" }
  let(:earlier) { '2026-12-19T12:00:00Z' }
  let(:later) { '2026-12-20T12:00:00Z' }
  let(:merged_at) { '2026-12-21T12:00:00Z' }
  let(:failure) { { sha: 'f' * 40, conclusion: 'FAILURE', completed_at: earlier } }
  let(:recovery) { { sha: commit, completed_at: later } }
  let(:episode) { { workflow_id: 'example', check_name: 'CI', failures: [failure], recovery: recovery } }
  let(:history) { { total: 2, examined: 2, truncated: false, incomplete: false, episodes: [episode] } }
  let(:closer) { { repository: repository, sha: revision, number: 3, at: merged_at } }
  let(:issue) do
    { number: 2, state: 'CLOSED', state_reason: 'COMPLETED', created_at: earlier, closed_at: merged_at, reopened_at: nil, closer: closer }
  end
  let(:links) { { observed_at: merged_at, truncated: false, issues: [issue] } }
  let(:event) do
    { source: 'github', repository: repository, kind: 'merged_pull_request', state: 'MERGED', number: 3,
      title: 'Fix readiness', url: "https://github.com/#{repository}/pull/3", closes: [2], head_sha: commit,
      occurred_at: merged_at, source_id: source_id, revision: revision, event_id: "#{source_id}:#{revision}",
      checks: { passed: 4, failed: 0, pending: 0, skipped: 0 }, check_history: history, issue_links: links }
  end

  def grade(**changes)
    evaluator.evaluate(repository: repository, events: [event.merge(changes)], title_bytes: 200)
  end

  it 'preserves one measured failure, later recovery and exact closure without changing the final check score' do
    expect(grade).to include(verified: true, score: 1.0, issue_links: links, check_history: history, head_sha: commit)
    expect(grade(checks: nil)).to include(verified: false, score: nil, issue_links: links, check_history: history, head_sha: commit)
  end

  it 'carries explicit gaps and unresolved failures without inventing a recovery' do
    incomplete = history.merge(total: 6, truncated: true, incomplete: true, episodes: [episode.merge(recovery: nil)])
    partial = links.merge(truncated: true, issues: [issue.merge(closer: nil)])
    expect(grade(check_history: incomplete, issue_links: partial)).to include(check_history: incomplete, issue_links: partial)
  end

  it 'rejects duplicated, malformed or misordered check histories' do
    variants = [history.merge(examined: 1, total: 1), history.merge(total: 30), history.merge(episodes: [episode, episode]),
                history.merge(episodes: [episode.merge(recovery: recovery.merge(sha: failure[:sha]))]),
                history.merge(episodes: [episode.merge(recovery: recovery.merge(completed_at: earlier))]),
                history.merge(episodes: [episode.merge(check_name: 'x' * 257)]),
                history.merge(episodes: [episode.merge(failures: [failure.merge(conclusion: 'SUCCESS')])])]
    variants.each do |variant|
      result = grade(check_history: variant)
      expect(result).not_to have_key(:check_history)
      expect(result[:issue_links]).to eq(links)
    end
  end

  it 'drops foreign, mismatched and oversize issue evidence' do
    [issue.merge(closer: closer.merge(repository: 'Other/service')), issue.merge(number: 5),
     issue.merge(body: 'unapproved'), issue.merge(reopened_at: '2026-12-26T12:00:00Z')].each do |wrong|
      expect(grade(issue_links: links.merge(issues: [wrong]))).not_to have_key(:issue_links)
    end
    expect(grade(issue_links: links.merge(issues: [issue] * 101))).not_to have_key(:issue_links)
  end

  it 'preserves a genuinely reopened issue as an ungraded observation' do
    source = "github:#{repository}:issue:2"
    opened = event.except(:closes, :checks, :head_sha, :issue_links, :check_history).merge(
      kind: 'open_issue', number: 2, url: "https://github.com/#{repository}/issues/2", state: 'OPEN',
      created_at: earlier, reopened_at: later, state_reason: 'REOPENED',
      source_id: source, event_id: "#{source}:#{merged_at}", revision: merged_at
    )
    result = evaluator.evaluate(repository: repository, events: [opened], title_bytes: 200)
    expect(result).to include(created_at: earlier, reopened_at: later, state_reason: 'REOPENED', verified: false, score: nil)
  end
end
