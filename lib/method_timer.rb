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

  SqlResult = Struct.new(:value, :sql_queries) do
    alias_method :summary, :value

    def sql_queries_count = sql_queries.size

    def sql_summary
      queries = sql_queries.group_by { |query| query.values_at(:sql, :location) }.map do |(sql, location), calls|
        durations = calls.map { |call| call.fetch(:duration) }
        { sql:, location:, count: calls.size, total_time: durations.sum, max_time: durations.max }
      end
      queries.sort_by! { |query| -query[:count] }
      return { queries: } if MethodTimer.format == :hash

      warn sql_summary_table(queries)
    end

    private

    def sql_summary_table(queries)
      return 'No SQL queries captured.' if queries.empty?

      count_width = ['Count'.size, queries.first[:count].to_s.size].max
      location_width = ['Location'.size, queries.map { |query| query[:location].to_s.size }.max].max
      template = "%#{count_width}s  %10s  %10s  %-#{location_width}s  %s"
      rows = queries.map do |query|
        sql = query[:sql].gsub(/[\r\n\t]/, "\r" => '\r', "\n" => '\n', "\t" => '\t')
        total_time = '%.5fs' % query[:total_time]
        max_time = '%.5fs' % query[:max_time]
        template % [query[:count], total_time, max_time, query[:location] || '-', sql]
      end
      [template % ['Count', 'SQL time', 'Max time', 'Location', 'SQL'], *rows].join("\n")
    end
  end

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
    def run(rss: false, with_sql: false)
      reset
      queries = [] if with_sql
      subscriber = subscribe_sql(queries) { |duration| record_sql(duration) }
      GC.start
      @rss_start = @rss_peak = rss ? current_rss : nil
      sampler = start_rss_sampler if rss
      @thread = Thread.current
      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      value = yield
      with_sql ? SqlResult.new(value, queries) : value
    ensure
      @grand_total = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
      @thread = nil
      unsubscribe_sql(subscriber)
      memory = finish_rss(sampler) if rss
      @last_measurement = { kind: :run, methods: stats, wall_t: @grand_total, overhead: @overhead, rss: memory }
      report if format == :table
    end

    def bench(rss: false, with_sql: false)
      reset
      queries = [] if with_sql
      sql = [0.0, 0] # [time, calls]
      subscriber = subscribe_sql(queries) do |duration|
        sql[0] += duration
        sql[1] += 1
      end
      GC.start
      @rss_start = @rss_peak = rss ? current_rss : nil
      sampler = start_rss_sampler if rss
      start = [Process.clock_gettime(Process::CLOCK_MONOTONIC), GC.total_time, GC.stat(:total_allocated_objects)]
      value = yield
      with_sql ? SqlResult.new(value, queries) : value
    ensure
      if start
        @last_measurement = {
          kind: :bench, methods: {}, wall_t: Process.clock_gettime(Process::CLOCK_MONOTONIC) - start[0],
          gc_t: (GC.total_time - start[1]) / 1_000_000_000.0, allocs: GC.stat(:total_allocated_objects) - start[2],
          sql_t: sql[0], sql_calls: sql[1]
        }
      end
      unsubscribe_sql(subscriber)
      @last_measurement[:rss] = finish_rss(sampler) if start && rss
      report if start && format == :table
    end
  end
end
