#!/usr/bin/env rake

require "bundler/gem_tasks"

require 'rspec/core/rake_task'
RSpec::Core::RakeTask.new(:spec)

require 'rubocop/rake_task'

namespace :derivatives do
  desc 'Run style checker'
  RuboCop::RakeTask.new(:rubocop) do |task|
    task.requires << 'rubocop-rspec'
    task.fail_on_error = true
  end
end

desc 'Run continuous integration build'
task ci: ['derivatives:rubocop', 'spec']

task default: :ci
