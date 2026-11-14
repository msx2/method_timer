# frozen_string_literal: true

RSpec.describe MethodTimer::Sql do
  subject(:timer) { MethodTimer }

  def instrument(**payload)
    ActiveSupport::Notifications.instrument('sql.active_record', sql: 'SELECT 1', name: 'Load', **payload)
  end

  it 'yields the timing of each query until unsubscribed' do
    timings = []
    subscriber = timer.send(:subscribe_sql) { |duration| timings << duration }
    instrument
    timer.send(:unsubscribe_sql, subscriber)
    instrument

    expect(timings.size).to eq(1)
    expect(timings.first).to be >= 0
  end

  it 'skips cached and schema queries' do
    timings = []
    subscriber = timer.send(:subscribe_sql) { |duration| timings << duration }
    instrument(cached: true)
    instrument(name: 'SCHEMA')
    timer.send(:unsubscribe_sql, subscriber)

    expect(timings).to be_empty
  end

  it 'ignores SQL from threads other than the subscribing thread' do
    timings = []
    subscriber = timer.send(:subscribe_sql) { |duration| timings << duration }
    Thread.new { 3.times { instrument } }.value
    instrument

    expect(timings.size).to eq(1)
  ensure
    timer.send(:unsubscribe_sql, subscriber)
  end

  it 'excludes GC pauses from SQL duration' do
    duration = nil
    subscriber = timer.send(:subscribe_sql) { |elapsed| duration = elapsed }
    gc_start = GC.total_time
    ActiveSupport::Notifications.instrument('sql.active_record', name: 'Load') { 3.times { GC.start } }
    gc_seconds = (GC.total_time - gc_start) / 1_000_000_000.0

    expect(duration).to be >= 0
    expect(duration).to be < gc_seconds
  ensure
    timer.send(:unsubscribe_sql, subscriber)
  end

  it 'measures SQL independently of wall-clock changes' do
    duration = nil
    allow(Time).to receive(:now).and_return(Time.at(100), Time.at(0))
    subscriber = timer.send(:subscribe_sql) { |elapsed| duration = elapsed }
    ActiveSupport::Notifications.instrument('sql.active_record', name: 'Load') { sleep(0.002) }

    expect(duration).to be >= 0.002
    expect(duration).to be < 1
  ensure
    timer.send(:unsubscribe_sql, subscriber)
  end

  it 'keeps SQL timing working when events do not expose GC time' do
    stub_const('ActiveSupport::Notifications::Event', Class.new(ActiveSupport::Notifications::Event) do
      undef_method :gc_time
    end)
    duration = nil
    subscriber = timer.send(:subscribe_sql) { |elapsed| duration = elapsed }
    ActiveSupport::Notifications.instrument('sql.active_record', name: 'Load') { sleep(0.002) }

    expect(duration).to be >= 0.002
    expect(duration).to be < 1
  ensure
    timer.send(:unsubscribe_sql, subscriber)
  end

  it 'does nothing without ActiveSupport' do
    hide_const('ActiveSupport::Notifications')

    expect(timer.send(:subscribe_sql) { raise 'not expected' }).to be_nil
    expect { timer.send(:unsubscribe_sql, nil) }.not_to raise_error
  end
end
