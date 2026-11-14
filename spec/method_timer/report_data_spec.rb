# frozen_string_literal: true

RSpec.describe MethodTimer::Reporter do
  subject(:timer) { MethodTimer }

  let(:target) { MethodTimerSpec::DataTarget.new }

  before do
    stub_const('MethodTimerSpec::DataTarget', Class.new do
      def counted = nil

      def query
        ActiveSupport::Notifications.instrument('sql.active_record', name: 'Load') { sleep(0.002) }
        :queried
      end

      def failing = raise('profile failed')
    end)
    allow(timer).to receive(:warn)
    timer.install(MethodTimerSpec::DataTarget, silence_sql: false)
    allow(timer).to receive(:warn).and_call_original
  end

  after { timer.format = :table }

  describe '.format' do
    it 'defaults to table output' do
      expect(timer.format).to eq(:table)
      expect { timer.run { target.counted } }.to output(/TOTAL \(wall time of run block\)/).to_stderr
    end

    it 'rejects unsupported formats without changing the current format' do
      expect { timer.format = :json }.to raise_error(ArgumentError)
      expect(timer.format).to eq(:table)
    end
  end

  describe 'hash output' do
    before { timer.format = :hash }

    it 'keeps run silent and preserves the block value' do
      value = nil
      expect do
        value = timer.run do
          target.counted
          :answer
        end
      end.not_to output.to_stderr

      expect(value).to eq(:answer)
      data = timer.report(threshold: 0)
      expect(data.keys).to contain_exactly(:methods, :totals, :rss)
      expect(data[:methods].fetch('DataTarget#counted')).to include(calls: 1, sql_calls: 0, sql_t: 0.0)
      expect(data[:totals]).to include(calls: 1, sql_calls: 0)
      expect(data[:totals][:wall_t]).to be >= 0
      expect(data[:totals][:overhead_t]).to be >= 0
      expect(data[:rss]).to be_nil
    end

    it 'keeps bench silent and exposes only its available metrics' do
      value = nil
      expect { value = timer.bench { target.query } }.not_to output.to_stderr

      expect(value).to eq(:queried)
      data = timer.report
      expect(data[:methods]).to eq({})
      expect(data[:totals].keys).to contain_exactly(:wall_t, :sql_t, :gc_t, :sql_calls, :allocs)
      expect(data[:totals]).to include(sql_calls: 1)
      expect(data[:totals][:sql_t]).to be >= 0.002
      expect(data[:rss]).to be_nil
    end

    it 'replaces the last measurement without modifying a previously returned hash' do
      timer.run { target.counted }
      first = timer.report(threshold: 0)
      timer.run { 3.times { target.counted } }
      second = timer.report(threshold: 0)

      expect(first[:methods].fetch('DataTarget#counted')[:calls]).to eq(1)
      expect(first[:totals][:calls]).to eq(1)
      expect(second[:methods].fetch('DataTarget#counted')[:calls]).to eq(3)
      expect(second[:totals][:calls]).to eq(3)
    end

    it 'replaces a run with a bench and a bench with a run' do
      timer.run { target.counted }
      timer.bench { target.query }
      benchmark = timer.report
      expect(benchmark[:methods]).to eq({})
      expect(benchmark[:totals]).to include(sql_calls: 1)

      timer.run { 2.times { target.counted } }
      profile = timer.report(threshold: 0)
      expect(profile[:methods].keys).to eq(['DataTarget#counted'])
      expect(profile[:totals]).to include(calls: 2, sql_calls: 0)
      expect(benchmark[:totals]).to include(sql_calls: 1)
    end

    %i[run bench].each do |operation|
      it "can print and retrieve the same #{operation} after changing format" do
        timer.public_send(operation) { target.query }
        first = timer.report(threshold: 0)
        timer.format = :table
        label = operation == :run ? /TOTAL \(wall time of run block\)/ : /wall.*\nGC.*\nSQL/m
        expect { timer.report(threshold: 0) }.to output(label).to_stderr
        timer.format = :hash

        expect(timer.report(threshold: 0)).to eq(first)
      end

      it "captures RSS for #{operation} without exposing mutable internal data" do
        allow(timer).to receive_messages(start_rss_sampler: :sampler)
        allow(timer).to receive(:current_rss).and_return(100, 200)
        allow(timer).to receive(:stop_rss_sampler).with(:sampler).and_return(500)
        timer.public_send(operation, rss: true) { target.counted }
        data = timer.report(threshold: 0)
        expect(data[:rss]).to eq(start: 100, peak: 500, end: 200)
        data[:rss][:peak] = 0
        data[:totals][:allocs] = -1
        data[:methods].each_value { |stats| stats[:calls] = 999 }
        fresh = timer.report(threshold: 0)

        expect(fresh[:rss]).to eq(start: 100, peak: 500, end: 200)
        expect(fresh[:totals][:allocs]).to be >= 0
        expect(fresh[:methods].values.map { |stats| stats[:calls] }).to eq(operation == :run ? [1] : [])
        timer.public_send(operation) { nil }
        expect(timer.report[:rss]).to be_nil
      end

      it "retains the #{operation} measurements without swallowing a block exception" do
        expect { timer.public_send(operation) { target.failing } }.to raise_error(RuntimeError, 'profile failed')
        data = timer.report(threshold: 0)

        expect(data[:totals][:wall_t]).to be >= 0
        expect(data[:methods].keys).to eq(operation == :run ? ['DataTarget#failing'] : [])
      end
    end

    it 'does not remeasure bench metrics when report is called later' do
      timer.bench { target.query }
      first = timer.report
      100.times { Object.new }
      GC.start

      expect(timer.report).to eq(first)
    end

    it 'keeps captured labels and overhead when another class is installed' do
      timer.run { target.counted }
      first = timer.report(threshold: 0)
      stub_const('OtherSpec::Target', Class.new { def call = nil })

      expect { timer.install(OtherSpec::Target, strip_root: false, silence_sql: false) }
        .to output(/instrumented/).to_stderr

      expect(timer.report(threshold: 0)).to eq(first)
    end

    %i[reset uninstall].each do |operation|
      it "clears the last measurement on #{operation} without changing the format" do
        timer.run { target.counted }
        timer.public_send(operation)

        expect(timer.format).to eq(:hash)
        expect(timer.report).to include(methods: {}, rss: nil)
        expect(timer.report[:totals]).to include(wall_t: 0.0, calls: 0)
      end
    end
  end

  describe '.report selection' do
    let(:measurements) do
      {
        'Alpha#ruby' => { self_t: 9.0, sql_t: 1.0, gc_t: 1.0, total_t: 10.0, calls: 2, sql_calls: 2, allocs: 4 },
        'Beta#sql' => { self_t: 8.0, sql_t: 6.0, gc_t: 1.0, total_t: 12.0, calls: 5, sql_calls: 8, allocs: 8 },
        'Gamma#gc' => { self_t: 7.0, sql_t: 0.0, gc_t: 5.0, total_t: 7.0, calls: 1, sql_calls: 0, allocs: 100 }
      }
    end

    before do
      timer.format = :hash
      allow(timer).to receive(:stats).and_return(measurements)
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC).and_return(100.0, 130.0)
      timer.run { nil }
    end

    {
      self: %w[Alpha#ruby Gamma#gc Beta#sql],
      total: %w[Beta#sql Alpha#ruby Gamma#gc],
      sql: %w[Beta#sql Alpha#ruby Gamma#gc],
      gc: %w[Gamma#gc Alpha#ruby Beta#sql],
      calls: %w[Beta#sql Alpha#ruby Gamma#gc],
      sql_calls: %w[Beta#sql Alpha#ruby Gamma#gc],
      allocs: %w[Gamma#gc Beta#sql Alpha#ruby]
    }.each do |sort, names|
      it "sorts table and hash output by #{sort} descending" do
        expect(timer.report(sort:)[:methods].keys).to eq(names)
        timer.format = :table
        pattern = Regexp.new(names.map { |name| Regexp.escape(name) }.join('.*'), Regexp::MULTILINE)

        expect { timer.report(sort:) }.to output(pattern).to_stderr
      end
    end

    it 'keeps the default sorting by self Ruby time' do
      expect(timer.report[:methods].keys).to eq(%w[Alpha#ruby Gamma#gc Beta#sql])
    end

    it 'limits selected rows without changing totals' do
      data = timer.report(sort: :allocs, limit: 1)

      expect(data[:methods].keys).to eq(['Gamma#gc'])
      expect(data[:totals]).to include(
        wall_t: 30.0, ruby_t: 10.0, sql_t: 7.0, gc_t: 7.0, calls: 8, sql_calls: 10, allocs: 112
      )
    end

    it 'applies the existing total-time threshold before the limit' do
      data = timer.report(sort: :allocs, threshold: 8, limit: 1)

      expect(data[:methods].keys).to eq(['Beta#sql'])
      expect(data[:totals]).to include(calls: 8, allocs: 112)
    end

    it 'allows zero rows while keeping totals for every method' do
      expect(timer.report(limit: 0)).to include(methods: {})
      expect(timer.report(limit: 0)[:totals]).to include(calls: 8)
    end

    it 'allows limits larger than a native machine integer' do
      expect(timer.report(limit: 10**100)[:methods].size).to eq(3)
    end

    it 'does not let a caller mutate stored method metrics or totals' do
      data = timer.report
      data[:methods]['Alpha#ruby'][:calls] = 999
      data[:totals][:calls] = 999

      expect(timer.report[:methods]['Alpha#ruby'][:calls]).to eq(2)
      expect(timer.report[:totals][:calls]).to eq(8)
    end

    it 'rejects unknown sorting without printing a partial report' do
      timer.format = :table

      expect do
        expect { timer.report(sort: :missing) }.to raise_error(ArgumentError)
      end.not_to output.to_stderr
    end

    [-1, 1.5, '1', false].each do |limit|
      it "rejects invalid limit #{limit.inspect}" do
        expect { timer.report(limit:) }.to raise_error(ArgumentError)
      end
    end
  end
end
