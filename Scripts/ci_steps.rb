require 'yaml'

job = ARGV.fetch(0)
steps = YAML.load_file('.github/workflows/ci.yml').fetch('jobs').fetch(job).fetch('steps')
failed = nil
steps.select { |step| step.key?('run') }.each do |step|
  abort "Conditional shell step needs a local equivalent: #{step}" if step.key?('if')
  label = step.fetch('name', step.fetch('run').lines.first.strip)
  puts "\n#{job} / #{label}"
  $stdout.flush
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  ok = system(step.fetch('env', {}), '/bin/bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c', step.fetch('run'))
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  puts format('%s / %s (%.1fs)', job, label, elapsed)
  next if ok

  failed = "#{job} / #{label}"
  break
end
summary = ENV.fetch('GITHUB_STEP_SUMMARY')
puts File.read(summary) if File.file?(summary)
abort "Failed CI step: #{failed}" if failed
