#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export RUNNER_TEMP="$scratch" GITHUB_STEP_SUMMARY="$scratch/summary"
export GITHUB_RUN_ID="local-$(date +%Y%m%d-%H%M%S)" GITHUB_RUN_ATTEMPT=1 CI=true
export PACEMARK_SHARED_TEST_MACHINE=1
# Keep command order, step environment, and suite filters in the workflow.
ruby -ryaml - "$@" <<'RUBY'
jobs = YAML.load_file('.github/workflows/ci.yml').fetch('jobs')
selected = ARGV.empty? ? jobs.keys : ARGV
missing = selected - jobs.keys
abort "Unknown CI jobs: #{missing.join(', ')}" unless missing.empty?
failed = []
selected.each do |job|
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
