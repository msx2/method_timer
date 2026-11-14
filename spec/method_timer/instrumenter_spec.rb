# frozen_string_literal: true

RSpec.describe MethodTimer::Instrumenter do
  subject(:timer) { MethodTimer }

  let(:target_class) do
    Class.new do
      def call(value, key:, &block) = block ? yield(value, key) : [value, key]

      def assign=(value)
        @value = value
      end

      def visible_helper = hidden_helper

      protected

      def guarded_helper = :guarded

      private

      def hidden_helper = :hidden
    end
  end
  let(:target) { MethodTimerSpec::Target.new }

  before do
    stub_const('MethodTimerSpec::Target', target_class)
    allow(timer).to receive(:warn)
    timer.install(MethodTimerSpec, silence_sql: false)
  end

  describe '.install' do
    it 'forwards positional, keyword and block arguments' do
      expect(target.call(1, key: 2)).to eq([1, 2])
      expect(target.call(1, key: 2) { |value, key| value + key }).to eq(3)
    end

    it 'keeps private methods private' do
      expect { target.hidden_helper }.to raise_error(NoMethodError)
      expect(target.visible_helper).to eq(:hidden)
    end

    it 'adds no allocations of its own while actively profiling calls' do
      allocations = nil
      timer.run do
        1_000.times { target.assign = 1 }
        allocations_before = GC.stat(:total_allocated_objects)
        1_000.times { target.assign = 1 }
        allocations = GC.stat(:total_allocated_objects) - allocations_before
      end

      expect(allocations).to be < 10
      expect(timer.stats.fetch('Target#assign=')[:calls]).to eq(2_000)
    end

    it 'strips the namespace shared by all instrumented classes from labels' do
      timer.run { target.call(1, key: 2) }

      expect(timer.stats.keys).to include('Target#call')
    end

    it 'keeps results distinct across installs of classes with the same short name' do
      timer.uninstall
      stub_const('MethodTimerSpec::First::Service', Class.new { def call = :first })
      stub_const('MethodTimerSpec::Second::Service', Class.new { def call = :second })
      timer.install(MethodTimerSpec::First::Service, silence_sql: false)
      timer.run { 2.times { MethodTimerSpec::First::Service.new.call } }

      expect(timer.stats['Service#call']).to include(calls: 2)

      timer.install(MethodTimerSpec::Second::Service, silence_sql: false)
      expect(timer.stats['First::Service#call']).to include(calls: 2)

      timer.run do
        2.times { MethodTimerSpec::First::Service.new.call }
        MethodTimerSpec::Second::Service.new.call
      end

      expect(timer.stats['First::Service#call']).to include(calls: 2)
      expect(timer.stats['Second::Service#call']).to include(calls: 1)
      allow(timer).to receive(:warn).and_call_original
      expect { timer.report(threshold: 0) }
        .to output(/(?=.*First::Service#call)(?=.*Second::Service#call).*\(3 calls x/m).to_stderr
    end

    it 'keeps the full namespace with strip_root: false' do
      stub_const('MethodTimerSpec::Full', Class.new { def full = :full })
      timer.install(MethodTimerSpec::Full, silence_sql: false, strip_root: false)
      timer.run do
        target.call(1, key: 2)
        MethodTimerSpec::Full.new.full
      end

      expect(timer.stats.keys).to include('MethodTimerSpec::Target#call', 'MethodTimerSpec::Full#full')
    end

    it 'reports methods of directly included modules under the module name' do
      stub_const('MethodTimerSpec::Mixin', Module.new { def mixed_in = :mixed })
      stub_const('MethodTimerSpec::WithMixin', Class.new { include MethodTimerSpec::Mixin })
      timer.install(MethodTimerSpec::WithMixin, silence_sql: false, strip_root: false)
      timer.run { MethodTimerSpec::WithMixin.new.mixed_in }

      expect(timer.stats).to include('MethodTimerSpec::Mixin#mixed_in')
    end

    it 'keeps calibration out of the stats, across repeated installs' do
      timer.install(MethodTimerSpec, silence_sql: false)

      expect(timer.stats).to be_empty
      expect(MethodTimer::Recorder::NAMES.count('MethodTimer#calibration')).to eq(1)
    end

    it 'measures a positive per-call overhead' do
      expect(timer.send(:calibrate)).to be > 0
    end
  end

  describe '.install with only:' do
    before { timer.uninstall }

    it 'wraps only selected methods instead of merely hiding other results' do
      timer.install(MethodTimerSpec::Target, only: [:visible_helper], silence_sql: false)
      result = timer.run do
        target.call(1, key: 2)
        target.visible_helper
      end

      expect(result).to eq(:hidden)
      expect(timer.stats.keys).to eq(['Target#visible_helper'])
      expect(target.method(:call).owner).to eq(MethodTimerSpec::Target)
      expect(target.method(:hidden_helper).owner).to eq(MethodTimerSpec::Target)
    end

    it 'can select private methods without changing their visibility' do
      timer.install(MethodTimerSpec::Target, only: [:hidden_helper], silence_sql: false)
      timer.run { target.visible_helper }

      expect(timer.stats.keys).to eq(['Target#hidden_helper'])
      expect { target.hidden_helper }.to raise_error(NoMethodError)
      expect(target.method(:visible_helper).owner).to eq(MethodTimerSpec::Target)
    end

    it 'can select protected methods without changing their visibility' do
      timer.install(MethodTimerSpec::Target, only: [:guarded_helper], silence_sql: false)
      timer.run { target.send(:guarded_helper) }

      expect(timer.stats.keys).to eq(['Target#guarded_helper'])
      expect(target_class.protected_instance_methods).to include(:guarded_helper)
      expect { target.guarded_helper }.to raise_error(NoMethodError)
    end

    it 'filters classes and directly included modules throughout a namespace' do
      stub_const('MethodTimerSpec::Mixin', Module.new do
        def mixed_in = :mixed

        def skipped_mixin = :skipped
      end)
      stub_const('MethodTimerSpec::Extra', Class.new do
        include MethodTimerSpec::Mixin
        def selected = :selected

        def skipped = :skipped
      end)
      timer.install(MethodTimerSpec, only: %i[selected mixed_in], silence_sql: false)
      extra = MethodTimerSpec::Extra.new
      timer.run do
        target.visible_helper
        extra.selected
        extra.mixed_in
        extra.skipped
        extra.skipped_mixin
      end

      expect(timer.stats.keys).to contain_exactly('Extra#selected', 'Mixin#mixed_in')
      expect(extra.method(:skipped).owner).to eq(MethodTimerSpec::Extra)
      expect(extra.method(:skipped_mixin).owner).to eq(MethodTimerSpec::Mixin)
      expect(timer.uninstall).to eq(2)
    end

    [[], [:missing]].each do |filter|
      it "adds no instrumentation when only: #{filter.inspect} matches no methods" do
        timer.install(MethodTimerSpec::Target, only: filter, silence_sql: false)
        timer.run { target.visible_helper }

        expect(timer.stats).to be_empty
        expect(target.method(:visible_helper).owner).to eq(MethodTimerSpec::Target)
        expect(timer.uninstall).to eq(0)
      end
    end

    it 'instruments all methods when only: nil is passed explicitly' do
      timer.install(MethodTimerSpec::Target, only: nil, silence_sql: false)
      timer.run { target.visible_helper }

      expect(timer.stats.keys).to contain_exactly('Target#visible_helper', 'Target#hidden_helper')
    end

    it 'requires uninstall before changing the filter of an instrumented owner' do
      timer.install(MethodTimerSpec::Target, only: [:visible_helper], silence_sql: false)
      timer.install(MethodTimerSpec::Target, only: [:hidden_helper], silence_sql: false)
      timer.run { target.visible_helper }
      expect(timer.stats.keys).to eq(['Target#visible_helper'])

      timer.uninstall
      timer.install(MethodTimerSpec::Target, only: [:hidden_helper], silence_sql: false)
      timer.run { target.visible_helper }
      expect(timer.stats.keys).to eq(['Target#hidden_helper'])
    end

    [false, :call, 'call', ['call'], [:call, 'hidden_helper']].each do |filter|
      it "rejects only: #{filter.inspect} before adding instrumentation" do
        expect { timer.install(MethodTimerSpec::Target, only: filter, silence_sql: false) }
          .to raise_error(ArgumentError, 'only must be an array of symbols or nil')

        expect(target.method(:call).owner).to eq(MethodTimerSpec::Target)
        expect(timer.uninstall).to eq(0)
      end
    end
  end

  describe '.uninstall' do
    context 'with an instrumented constructor' do
      let(:target_class) do
        Class.new do
          attr_reader :value

          def initialize(value, suffix:)
            @value = yield("#{value}#{suffix}")
          end
        end
      end

      [nil, false, true].each do |verbosity|
        it "removes constructor wrappers silently and preserves verbosity #{verbosity.inspect}" do
          previous = $VERBOSE
          $VERBOSE = verbosity

          timer.run { target_class.new('before', suffix: '!') { |value| value.upcase } }
          expect(timer.stats.fetch('Target#initialize')[:calls]).to eq(1)
          expect { timer.uninstall }.not_to output.to_stderr

          expect($VERBOSE).to eq(verbosity)
          expect(target_class.instance_method(:initialize).owner).to eq(target_class)
          expect(target_class.private_instance_methods).to include(:initialize)
          expect(target_class.new('after', suffix: '!') { |value| value.upcase }.value).to eq('AFTER!')
        ensure
          $VERBOSE = previous
        end
      end

      it 'restores verbosity when removing a constructor wrapper raises' do
        timer.uninstall
        timer.install(target_class, only: [:initialize], silence_sql: false)
        wrapper = target_class.instance_method(:initialize).owner
        wrapper.freeze
        previous = $VERBOSE
        $VERBOSE = true

        expect { timer.uninstall }.to raise_error(FrozenError)
        expect($VERBOSE).to be(true)
      ensure
        $VERBOSE = previous
        timer.instance_variable_get(:@instrumented).delete(target_class)
      end
    end

    it 'removes the wrappers so calls are no longer timed' do
      expect(timer.uninstall).to eq(1)
      timer.run { target.call(1, key: 2) }

      expect(target.method(:call).owner).to eq(MethodTimerSpec::Target)
      expect(timer.stats).to be_empty
    end

    it 'keeps instrumented methods working, private ones included' do
      timer.uninstall

      expect(target.call(1, key: 2)).to eq([1, 2])
      expect(target.visible_helper).to eq(:hidden)
      expect { target.hidden_helper }.to raise_error(NoMethodError)
    end

    it 'allows installing again from scratch' do
      timer.uninstall
      timer.install(MethodTimerSpec, silence_sql: false)
      timer.run { target.call(1, key: 2) }

      expect(timer.stats['Target#call'][:calls]).to eq(1)
    end
  end

  describe 'SQL logging' do
    let(:logger) { Object.new }

    before do
      stub_const('ActiveRecord::Base', Class.new do
        class << self
          attr_accessor :logger
        end
      end)
      ActiveRecord::Base.logger = logger
    end

    it 'silences SQL until uninstall restores the original logger' do
      timer.install(MethodTimerSpec)
      expect(ActiveRecord::Base.logger).to be_nil

      timer.uninstall

      expect(ActiveRecord::Base.logger).to equal(logger)
    end

    it 'preserves the original logger across repeated installs' do
      2.times { timer.install(MethodTimerSpec) }
      timer.uninstall

      expect(ActiveRecord::Base.logger).to equal(logger)
    end

    it 'does not overwrite a logger replaced while profiling' do
      timer.install(MethodTimerSpec)
      replacement = Object.new
      ActiveRecord::Base.logger = replacement
      timer.uninstall

      expect(ActiveRecord::Base.logger).to equal(replacement)
    end

    it 'leaves the logger unchanged with silence_sql: false' do
      timer.install(MethodTimerSpec, silence_sql: false)
      expect(ActiveRecord::Base.logger).to equal(logger)

      timer.uninstall

      expect(ActiveRecord::Base.logger).to equal(logger)
    end

    it 'rejects an invalid filter before silencing SQL' do
      expect { timer.install(MethodTimerSpec, only: :call) }
        .to raise_error(ArgumentError, 'only must be an array of symbols or nil')

      expect(ActiveRecord::Base.logger).to equal(logger)
    end

    it 'captures the current logger when installed again after uninstall' do
      timer.install(MethodTimerSpec)
      timer.uninstall
      replacement = Object.new
      ActiveRecord::Base.logger = replacement
      timer.install(MethodTimerSpec)
      timer.uninstall

      expect(ActiveRecord::Base.logger).to equal(replacement)
    end

    it 'remembers an initially nil logger across repeated installs' do
      ActiveRecord::Base.logger = nil
      timer.install(MethodTimerSpec)
      ActiveRecord::Base.logger = logger
      timer.install(MethodTimerSpec)
      timer.uninstall

      expect(ActiveRecord::Base.logger).to be_nil
    end
  end

  describe '.common_namespace' do
    it 'returns the longest shared namespace' do
      expect(timer.common_namespace(%w[A::B::C A::B::D::E])).to eq('A::B')
    end

    it 'always leaves the leaf segment' do
      expect(timer.common_namespace(%w[A::B])).to eq('A')
      expect(timer.common_namespace(%w[A::B A::B])).to eq('A')
    end

    it 'returns an empty string when nothing is shared' do
      expect(timer.common_namespace(%w[A::B C::D])).to eq('')
      expect(timer.common_namespace([])).to eq('')
    end
  end
end
