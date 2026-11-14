# frozen_string_literal: true

module MethodTimer
  # Renders the last measurement as a table or a detached hash.
  module Reporter
    SORT_KEYS = { self: nil, total: :total_t, sql: :sql_t, gc: :gc_t, calls: :calls,
                  sql_calls: :sql_calls, allocs: :allocs }.freeze

    attr_reader :format

    def format=(value)
      raise ArgumentError, 'format must be :table or :hash' unless %i[table hash].include?(value)
      @format = value
    end

    def report(threshold: 0.001, sort: :self, limit: nil)
      raise ArgumentError, "unknown sort: #{sort.inspect}" unless SORT_KEYS.key?(sort)
      valid_limit = limit.nil? || (limit.is_a?(Integer) && limit >= 0)
      raise ArgumentError, 'limit must be a non-negative integer or nil' unless valid_limit
      measurement = @last_measurement || { kind: :run, methods: {}, wall_t: 0.0, overhead: 0.0, rss: nil }
      all = measurement[:methods]
      key = SORT_KEYS.fetch(sort)
      rows = all.reject { |_, values| values[:total_t] < threshold }
                .sort_by { |name, values| [-(key ? values.fetch(key) : self_ruby(values)), name] }
      rows = rows.first([limit, rows.length].min) if limit
      data = { methods: rows.to_h.transform_values(&:dup), totals: measurement_totals(measurement),
               rss: measurement[:rss]&.dup }
      return data if format == :hash
      if measurement[:kind] == :bench
        report_bench(data[:totals], data[:rss])
      else
        report_profile(data, measurement[:overhead], all.keys)
      end
    end

    private

    def self_ruby(stats)
      stats[:self_t] - stats[:sql_t] - stats[:gc_t]
    end

    def measurement_totals(measurement)
      return measurement.slice(:wall_t, :sql_t, :gc_t, :sql_calls, :allocs) if measurement[:kind] == :bench
      values = measurement[:methods].values
      calls = values.sum { |value| value[:calls] }
      {
        wall_t: measurement[:wall_t], ruby_t: values.sum(0.0) { |value| self_ruby(value) },
        sql_t: values.sum(0.0) { |value| value[:sql_t] }, gc_t: values.sum(0.0) { |value| value[:gc_t] },
        calls:, sql_calls: values.sum { |value| value[:sql_calls] }, allocs: values.sum { |value| value[:allocs] },
        overhead_t: calls * measurement[:overhead]
      }
    end

    def report_profile(data, overhead, names)
      @name_width = [65, *names.map(&:length)].max
      warn "\n%-*s %10s %10s %10s %10s %10s %10s %12s" %
        [@name_width, 'method', 'self(ruby)', 'self(sql)', 'self(gc)', 'total', 'calls', 'sql calls', 'allocs']
      warn '-' * (@name_width + 79)
      data[:methods].each do |name, v|
        warn '%-*s %9.5fs %9.5fs %9.5fs %9.5fs %10d %10d %12d' %
          [@name_width, name, self_ruby(v), v[:sql_t], v[:gc_t], v[:total_t], v[:calls], v[:sql_calls], v[:allocs]]
      end
      warn '-' * (@name_width + 79)
      report_totals(data[:totals], overhead)
      report_rss(data[:rss]) if data[:rss] && data[:rss][:peak]
      warn '-' * (@name_width + 79)
    end

    def report_totals(totals, overhead)
      w = @name_width
      warn '%-*s %10s %10s %10s %9.5fs' % [w, 'TOTAL (wall time of run block)', '', '', '', totals[:wall_t]]
      warn '%-*s %9.5fs' % [w, '  of which captured (sum of self ruby)', totals[:ruby_t]]
      warn '%-*s %10s %9.5fs %10s %10s %10s %10d' %
        [w, '  of which SQL (sum of self sql / calls)', '', totals[:sql_t], '', '', '', totals[:sql_calls]]
      warn '%-*s %10s %10s %9.5fs' % [w, '  of which GC (sum of self gc)', '', '', totals[:gc_t]]
      warn '%-*s %9.5fs  (%d calls x %.2fµs, counted in callers\' self)' %
        [w, '  of which instrumentation overhead (estimated)', totals[:overhead_t], totals[:calls], overhead * 1e6]
      warn '%-*s %10s %10s %10s %10s %10s %10s %12d' %
        [w, '  total allocations (sum of self allocs)', '', '', '', '', '', '', totals[:allocs]]
    end

    def report_bench(totals, rss)
      warn "\n%-20s %9.3fs" % ['wall', totals[:wall_t]]
      warn '%-20s %9.3fs' % ['GC', totals[:gc_t]]
      warn '%-20s %9.3fs (%d queries)' % ['SQL', totals[:sql_t], totals[:sql_calls]]
      warn '%-20s %10d' % ['allocations', totals[:allocs]]
      report_rss(rss) if rss
    end

    def report_rss(rss)
      warn ''
      warn '%-*s %10s' % [@name_width, '  RSS start', format_bytes(rss[:start])]
      warn '%-*s %10s' %
        [@name_width, "  RSS peak (sampled every #{Memory::RSS_INTERVAL}s)", format_bytes(rss[:peak])]
      warn '%-*s %10s' % [@name_width, '  RSS end', format_bytes(rss[:end])]
      return unless rss[:peak] && rss[:start]

      warn '%-*s %10s' % [@name_width, '  RSS growth (peak - start)', format_bytes(rss[:peak] - rss[:start])]
    end

    def format_bytes(bytes)
      return '-' unless bytes
      value = bytes.to_f
      %w[B KB MB GB].each do |unit|
        return '%.1f%s' % [value, unit] if value < 1024 || unit == 'GB'
        value /= 1024
      end
    end
  end
end
