#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export RUNNER_TEMP="$scratch" GITHUB_STEP_SUMMARY="$scratch/summary"
export GITHUB_RUN_ID="local-$(date +%Y%m%d-%H%M%S)" GITHUB_RUN_ATTEMPT=1 CI=true
export PACEMARK_SHARED_TEST_MACHINE=1
# Xiabo runners check out the revision without a base branch. The workflow compares against
# origin/main (GitHub fetches full history), so supply the base the way GitHub would know it.
if ! git rev-parse --verify --quiet origin/main >/dev/null; then
    if [[ $(git rev-list --parents -n 1 HEAD | wc -w) -ge 3 ]]; then
        # A PR merge result: its first parent is the base tip.
        git update-ref refs/remotes/origin/main HEAD^1
    else
        git fetch --quiet --no-tags origin main:refs/remotes/origin/main || echo "ci-local: no origin/main base available" >&2
    fi
fi
# Keep command order, step environment, and suite filters in the workflow.
ruby -ryaml - "$@" <<'RUBY'
jobs = YAML.load_file('.github/workflows/ci.yml').fetch('jobs')
# `changes` is GitHub's path helper, not a check; jobs gated on it ask the same script here.
jobs.delete('changes')
selected = ARGV.empty? ? jobs.keys : ARGV
missing = selected - jobs.keys
abort "Unknown CI jobs: #{missing.join(', ')}" unless missing.empty?
failed = []
selected.each do |job|
  gate = jobs.fetch(job)['if'].to_s
  if gate.include?('needs.changes.outputs.ui') && `Scripts/ci-ui-changed.sh`.strip != 'true'
    puts "\n#{job} / skipped: no UI paths changed (Scripts/ci-ui-changed.sh)"
    next
  end
  jobs.fetch(job).fetch('steps').each do |step|
    next unless step.key?('run')
    abort "Conditional shell step needs a local equivalent: #{step}" if step.key?('if')
    label = step.fetch('name', step.fetch('run').lines.first.strip)
    puts "\n#{job} / #{label}"
    $stdout.flush
    unless system(step.fetch('env', {}), '/bin/bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c', step.fetch('run'))
      failed << "#{job} / #{label}"
      # GitHub skips the remaining steps in a failed job. The other jobs still run.
      break
    end
  end
end
summary = ENV.fetch('GITHUB_STEP_SUMMARY')
puts File.read(summary) if File.file?(summary)
abort "Failed CI steps:\n#{failed.join("\n")}" unless failed.empty?
RUBY
