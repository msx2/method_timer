# Class methods, modules and inheritance

[README](../../README.md) · [Installation reference](../reference.md#install)

Instance methods are profiled by default. Add `singleton: true` to include class and module
entry points, including implementations reached through `extend`, `extend self` and
`module_function`.

## A complete example

```ruby
require 'method_timer'

module BillingExample
  module Names
    def normalize(value) = value.strip.downcase
  end

  class Base
    def self.call(value) = value
  end

  class Service < Base
    include Names
    extend Names

    def self.call(value)
      super(normalize(value))
    end

    def call(value) = normalize(value)
  end

  module Functions
    def slug(value) = value.downcase.tr(' ', '-')
    module_function :slug
  end

  module Helpers
    extend self

    def call(value) = value.upcase
  end
end

MethodTimer.install(BillingExample, singleton: true)
results = MethodTimer.run do
  [
    BillingExample::Service.call(' Invoice '),
    BillingExample::Service.new.call(' Invoice '),
    BillingExample::Functions.slug('Hello World'),
    BillingExample::Helpers.call('memo')
  ]
end
MethodTimer.report(threshold: 0)
shared_calls = MethodTimer.stats.fetch('Names#normalize')[:calls]
MethodTimer.uninstall
```

`results` is `["invoice", "invoice", "hello-world", "MEMO"]`. Reprinting with `threshold: 0`
reveals even the tiny methods that the default one-millisecond threshold may hide.

Complete stderr captured on Ruby 4.0.9 (arm64 macOS). The first table is printed by
`run` with the default threshold: all methods are too small to appear, but totals still
include them. The second is the same saved measurement printed by `report(threshold: 0)`.
Values below five decimal places round to `0.00000s`; that does not mean no work occurred.

```text
MethodTimer: instrumented 7 classes/modules under BillingExample (overhead 0.63µs per call).

method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.00002s
  of which captured (sum of self ruby)                              0.00001s
  of which SQL (sum of self sql / calls)                                       0.00000s                                           0
  of which GC (sum of self gc)                                                            0.00000s
  of which instrumentation overhead (estimated)                     0.00000s  (7 calls x 0.63µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                      43
------------------------------------------------------------------------------------------------------------------------------------------------

method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
Service.call                                                        0.00001s   0.00000s   0.00000s   0.00001s          1          0           10
Names#normalize                                                     0.00000s   0.00000s   0.00000s   0.00000s          2          0           12
Functions.slug                                                      0.00000s   0.00000s   0.00000s   0.00000s          1          0            8
Base.call                                                           0.00000s   0.00000s   0.00000s   0.00000s          1          0            3
Helpers#call                                                        0.00000s   0.00000s   0.00000s   0.00000s          1          0            5
Service#call                                                        0.00000s   0.00000s   0.00000s   0.00000s          1          0            5
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.00002s
  of which captured (sum of self ruby)                              0.00001s
  of which SQL (sum of self sql / calls)                                       0.00000s                                           0
  of which GC (sum of self gc)                                                            0.00000s
  of which instrumentation overhead (estimated)                     0.00000s  (7 calls x 0.63µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                      43
------------------------------------------------------------------------------------------------------------------------------------------------
```

## Why the labels differ

- `Service.call` and `Service#call` are different definitions and have separate rows.
- `super` reaches `Base.call`, which is installed through the same namespace.
- `Names#normalize` is the shared owner implementation. The class reaches it through
  `extend`; an instance reaches it through `include`. It is wrapped once, not once per receiver.
- `Functions.slug` is the singleton copy made by `module_function`. Its original instance
  definition remains private.
- `Helpers#call` belongs to the module used by `extend self`, so it retains its `#` owner label.

Self time excludes instrumented children; inclusive total time includes them. Do not add
`Service.call` and `Base.call` totals to estimate the run's wall time.

## Filtering and scope

`only: [:call]` would select both instance and singleton methods named `call`, but not
`normalize` or `slug`. Their uninstrumented work would remain in the selected callers' self
time. Change an existing owner's filter only after `uninstall`.

Installing a subclass alone does not patch external parent implementations or their mixins.
Install those parents too, or choose a namespace containing them. Likewise, a shared module
retains the selection established when it was first instrumented, even if another class later
uses it through a different path.

Private and protected visibility, arguments, keywords and blocks are preserved.
Later definitions and anonymous mixins are not discovered. See the [full reference](../reference.md)
for installation and label rules.
