# frozen_string_literal: true

module MethodTimer
  # SQL tracking through ActiveRecord's `sql.active_record` notifications; a no-op without ActiveSupport.
  module Sql
    private

    def subscribe_sql
      return unless defined?(ActiveSupport::Notifications)

      thread = Thread.current
      ActiveSupport::Notifications.subscribe('sql.active_record') do |event|
        next unless Thread.current.equal?(thread)
        next if event.payload[:cached] || event.payload[:name] == 'SCHEMA'

        # shortcut: ActiveSupport < 7.2 lacks event GC timing; upgrade for a disjoint SQL/GC split.
        gc_ms = event.respond_to?(:gc_time) ? event.gc_time : 0.0
        yield((event.duration - gc_ms) / 1000.0)
      end
    end

    def unsubscribe_sql(subscriber)
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    end
  end
end
