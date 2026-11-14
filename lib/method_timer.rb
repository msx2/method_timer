# frozen_string_literal: true

require_relative 'method_timer/version'
require_relative 'method_timer/recorder'
require_relative 'method_timer/instrumenter'
require_relative 'method_timer/reporter'
require_relative 'method_timer/sql'
require_relative 'method_timer/memory'

# Times every method under a class or namespace, reporting self/total time, SQL time, GC time, allocations and
# call counts. See README.md for usage and how to read the report.
#
# The parts are modules extended onto MethodTimer, so they share its state and the generated wrappers call
# MethodTimer.enter / MethodTimer.leave directly, without an extra object per call.
module MethodTimer
  extend Recorder
  extend Instrumenter
  extend Reporter
  extend Sql
  extend Memory

  @depth = 0
  @thread = nil
  @instrumented = {}
  @grand_total = 0.0
  @overhead = 0.0
  @root = nil
  @strip_root = true
  @common_prefix = ''
  @name_width = 65
  @format = :table

  class << self
    def run(rss: false)
      reset
      subscriber = subscribe_sql { |duration| record_sql(duration) }
      GC.start
      @rss_start = @rss_peak = rss ? current_rss : nil
      sampler = start_rss_sampler if rss
      @thread = Thread.current
      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      yield
    ensure
      @grand_total = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
      @thread = nil
      memory = finish_rss(sampler) if rss
      unsubscribe_sql(subscriber)
      @last_measurement = { kind: :run, methods: stats, wall_t: @grand_total, overhead: @overhead, rss: memory }
      report if format == :table
    end

    def bench(rss: false)
      reset
      sql = [0.0, 0] # [time, calls]
      subscriber = subscribe_sql do |duration|
        sql[0] += duration
        sql[1] += 1
      end
      GC.start
      @rss_start = @rss_peak = rss ? current_rss : nil
      sampler = start_rss_sampler if rss
      start = [Process.clock_gettime(Process::CLOCK_MONOTONIC), GC.total_time, GC.stat(:total_allocated_objects)]
      yield
    ensure
      if start
        elapsed = [
          Process.clock_gettime(Process::CLOCK_MONOTONIC) - start[0],
          GC.total_time - start[1],
          GC.stat(:total_allocated_objects) - start[2]
        ]
        memory = finish_rss(sampler) if rss
        @last_measurement = {
          kind: :bench, methods: {}, wall_t: elapsed[0], gc_t: elapsed[1] / 1_000_000_000.0,
          allocs: elapsed[2], sql_t: sql[0], sql_calls: sql[1], rss: memory
        }
      end
      unsubscribe_sql(subscriber)
      report if elapsed && format == :table
    end
  end
end
