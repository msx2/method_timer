# frozen_string_literal: true

RSpec.describe MethodTimer::Instrumenter do
  subject(:timer) { MethodTimer }

  let(:target_class) do
    Class.new do
      def call = :instance

      def self.call = :singleton

      class << self
        def forward(value, key:, &block) = block ? yield(value, key) : [value, key]

        def assign=(value)
          @value = value
        end

        def visible = hidden

        protected

        def guarded = :guarded

        private

        def hidden = :hidden
      end
    end
  end

  before do
    stub_const('MethodTimerSpec::Service', target_class)
    allow(timer).to receive(:warn)
  end

  it 'keeps singleton methods untimed by default' do
    timer.install(MethodTimerSpec::Service, silence_sql: false)
    timer.run do
      MethodTimerSpec::Service.call
      MethodTimerSpec::Service.new.call
    end

    expect(timer.stats.keys).to eq(['Service#call'])
  end

  it 'distinguishes instance and singleton methods with the same name' do
    timer.install(MethodTimerSpec::Service, singleton: true, silence_sql: false)
    result = timer.run { [MethodTimerSpec::Service.call, MethodTimerSpec::Service.new.call] }

    expect(result).to eq(%i[singleton instance])
    expect(timer.stats.keys).to contain_exactly('Service.call', 'Service#call')
    expect(timer.stats.values.map { |stats| stats[:calls] }).to eq([1, 1])
  end

  it 'forwards positional arguments, keywords and blocks to singleton methods' do
    timer.install(MethodTimerSpec::Service, singleton: true, silence_sql: false)
    result = timer.run { MethodTimerSpec::Service.forward(1, key: 2) { |value, key| value + key } }

    expect(result).to eq(3)
    expect(MethodTimerSpec::Service.forward(1, key: 2)).to eq([1, 2])
    expect(timer.stats.fetch('Service.forward')[:calls]).to eq(1)
  end

  it 'preserves private and protected singleton method visibility' do
    timer.install(MethodTimerSpec::Service, singleton: true, silence_sql: false)
    result = timer.run { [MethodTimerSpec::Service.visible, MethodTimerSpec::Service.send(:guarded)] }

    expect(result).to eq(%i[hidden guarded])
    expect(timer.stats.keys).to contain_exactly('Service.visible', 'Service.hidden', 'Service.guarded')
    expect { MethodTimerSpec::Service.hidden }.to raise_error(NoMethodError)
    expect { MethodTimerSpec::Service.guarded }.to raise_error(NoMethodError)
    expect(target_class.singleton_class.protected_instance_methods).to include(:guarded)
  end

  it 'applies only: to both instance and singleton methods' do
    timer.install(MethodTimerSpec::Service, singleton: true, only: [:call], silence_sql: false)
    timer.run do
      MethodTimerSpec::Service.call
      MethodTimerSpec::Service.new.call
      MethodTimerSpec::Service.visible
    end

    expect(timer.stats.keys).to contain_exactly('Service.call', 'Service#call')
    expect(target_class.method(:visible).owner).to eq(target_class.singleton_class)
  end

  it 'adds no instrumentation with an empty selection' do
    timer.install(MethodTimerSpec::Service, singleton: true, only: [], silence_sql: false)
    timer.run do
      MethodTimerSpec::Service.call
      MethodTimerSpec::Service.new.call
    end

    expect(timer.stats).to be_empty
    expect(timer.uninstall).to eq(0)
  end

  it 'keeps actively profiled singleton calls allocation-free after warmup' do
    timer.install(MethodTimerSpec::Service, singleton: true, silence_sql: false)
    service = MethodTimerSpec::Service
    allocations = nil
    timer.run do
      1_000.times { service.assign = 1 }
      before = GC.stat(:total_allocated_objects)
      1_000.times { service.assign = 1 }
      allocations = GC.stat(:total_allocated_objects) - before
    end

    expect(allocations).to be < 10
    expect(timer.stats.fetch('Service.assign=')[:calls]).to eq(2_000)
  end

  %i[module namespace].each do |root|
    it "profiles module singleton methods and module_function under a #{root} root" do
      stub_const('MethodTimerSpec::Tools', Module.new do
        def self.call = :direct

        def utility = :utility
        module_function :utility
      end)
      scope = root == :module ? MethodTimerSpec::Tools : MethodTimerSpec
      timer.install(scope, singleton: true, silence_sql: false)
      result = timer.run { [MethodTimerSpec::Tools.call, MethodTimerSpec::Tools.utility] }

      expect(result).to eq(%i[direct utility])
      expect(timer.stats.keys).to contain_exactly('Tools.call', 'Tools.utility')
      expect(MethodTimerSpec::Tools.private_instance_methods(false)).to include(:utility)
    end
  end

  it 'instruments an owner shared by include and extend only once' do
    stub_const('MethodTimerSpec::Extension', Module.new do
      def mixed = :mixed

      def skipped = :skipped
    end)
    target_class.include(MethodTimerSpec::Extension)
    target_class.extend(MethodTimerSpec::Extension)
    timer.install(target_class, singleton: true, only: [:mixed], silence_sql: false)
    timer.run do
      target_class.mixed
      target_class.new.mixed
      target_class.skipped
    end

    expect(timer.stats.keys).to eq(['Extension#mixed'])
    expect(timer.stats.fetch('Extension#mixed')[:calls]).to eq(2)
    expect(target_class.method(:skipped).owner).to eq(MethodTimerSpec::Extension)
  end

  it 'profiles extend self under the shared module owner' do
    stub_const('MethodTimerSpec::Tools', Module.new do
      extend self

      def call = :extended_self
    end)
    timer.install(MethodTimerSpec::Tools, singleton: true, silence_sql: false)
    result = timer.run { MethodTimerSpec::Tools.call }

    expect(result).to eq(:extended_self)
    expect(timer.stats.keys).to eq(['Tools#call'])
    expect(timer.stats.fetch('Tools#call')[:calls]).to eq(1)
  end

  it 'records each extended module layer reached through super' do
    stub_const('MethodTimerSpec::BaseExtension', Module.new { def mixed = :base })
    stub_const('MethodTimerSpec::Extension', Module.new do
      include MethodTimerSpec::BaseExtension

      def mixed = [:extension, super]
    end)
    target_class.extend(MethodTimerSpec::Extension)
    timer.install(target_class, singleton: true, silence_sql: false)
    result = timer.run { target_class.mixed }

    expect(result).to eq(%i[extension base])
    expect(timer.stats.keys).to contain_exactly('Extension#mixed', 'BaseExtension#mixed')
    expect(timer.stats.values.map { |stats| stats[:calls] }).to eq([1, 1])
  end

  it 'records inherited singleton methods and super under their defining classes' do
    stub_const('MethodTimerSpec::Parent', Class.new { def self.call = :parent })
    stub_const('MethodTimerSpec::Child', Class.new(MethodTimerSpec::Parent) do
      def self.call = [:child, super]
    end)
    stub_const('MethodTimerSpec::InheritedChild', Class.new(MethodTimerSpec::Parent))
    timer.install(MethodTimerSpec, singleton: true, only: [:call], silence_sql: false)
    result = timer.run { [MethodTimerSpec::Child.call, MethodTimerSpec::InheritedChild.call] }

    expect(result).to eq([%i[child parent], :parent])
    expect(timer.stats.keys).to contain_exactly('Child.call', 'Parent.call')
    expect(timer.stats.fetch('Parent.call')[:calls]).to eq(2)
    expect(timer.stats.fetch('Child.call')[:calls]).to eq(1)
  end

  it 'does not instrument ancestors outside the installed scope' do
    stub_const('ExternalParent', Class.new { def self.call = :external })
    stub_const('MethodTimerSpec::Child', Class.new(ExternalParent))
    timer.install(MethodTimerSpec::Child, singleton: true, silence_sql: false)
    result = timer.run { MethodTimerSpec::Child.call }

    expect(result).to eq(:external)
    expect(timer.stats).to be_empty
    expect(ExternalParent.method(:call).owner).to eq(ExternalParent.singleton_class)
  end

  it 'can add singleton profiling after an instance-only install without double wrapping' do
    timer.install(target_class, silence_sql: false)
    2.times { timer.install(target_class, singleton: true, silence_sql: false) }
    timer.run { target_class.call }

    expect(timer.stats.fetch('Service.call')[:calls]).to eq(1)
    expect(target_class.method(:call).super_method.owner).to eq(target_class.singleton_class)
  end

  it 'keeps singleton labels distinct across installs with overlapping class names' do
    stub_const('OtherSpec::Service', Class.new { def self.call = :other })
    timer.install(target_class, singleton: true, silence_sql: false)
    timer.install(OtherSpec::Service, singleton: true, silence_sql: false)
    timer.run do
      2.times { target_class.call }
      OtherSpec::Service.call
    end

    expect(timer.stats.fetch('MethodTimerSpec::Service.call')[:calls]).to eq(2)
    expect(timer.stats.fetch('OtherSpec::Service.call')[:calls]).to eq(1)
  end

  it 'keeps full singleton labels with strip_root: false' do
    timer.install(target_class, singleton: true, strip_root: false, silence_sql: false)
    timer.run { target_class.call }

    expect(timer.stats.keys).to eq(['MethodTimerSpec::Service.call'])
  end

  it 'removes singleton, module and instance wrappers on uninstall' do
    stub_const('MethodTimerSpec::Extension', Module.new { def mixed = :mixed })
    target_class.extend(MethodTimerSpec::Extension)
    timer.install(target_class, singleton: true, silence_sql: false)
    timer.uninstall
    result = timer.run { [target_class.call, target_class.visible, target_class.mixed, target_class.new.call] }

    expect(result).to eq(%i[singleton hidden mixed instance])
    expect(timer.stats).to be_empty
    expect(target_class.method(:call).owner).to eq(target_class.singleton_class)
    expect(target_class.method(:mixed).owner).to eq(MethodTimerSpec::Extension)
    expect { target_class.hidden }.to raise_error(NoMethodError)
  end
end
