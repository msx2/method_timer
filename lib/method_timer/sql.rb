# frozen_string_literal: true

module MethodTimer
  # SQL tracking through ActiveRecord's `sql.active_record` notifications; a no-op without ActiveSupport.
  module Sql
    private

    def subscribe_sql(queries = nil)
      return unless defined?(ActiveSupport::Notifications)

      thread = Thread.current
      internal_paths = sql_internal_paths if queries
      ActiveSupport::Notifications.subscribe('sql.active_record') do |event|
        next unless Thread.current.equal?(thread)
        payload = event.payload
        next if payload[:cached] || payload[:name] == 'SCHEMA'

        # shortcut: ActiveSupport < 7.2 lacks event GC timing; upgrade for a disjoint SQL/GC split.
        gc_ms = event.respond_to?(:gc_time) ? event.gc_time : 0.0
        duration = (event.duration - gc_ms) / 1000.0
        yield(duration)
        if queries && (sql = payload[:sql])
          queries << { sql: sql.dup, location: sql_location(internal_paths), duration: }
        end
      end
    end

    def sql_internal_paths
      rails_paths = %w[activerecord activesupport activemodel].filter_map do |name|
        spec = Gem.loaded_specs[name]
        "#{spec.full_gem_path}/" if spec
      end
      ["#{__dir__}/", *rails_paths]
    end

    def sql_location(internal_paths)
      location = caller_locations.find do |frame|
        path = frame.absolute_path || frame.path
        !path.start_with?('<internal:', *internal_paths)
      end
      "#{location.absolute_path || location.path}:#{location.lineno}" if location
    end

    def unsubscribe_sql(subscriber)
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    end
  end
end
