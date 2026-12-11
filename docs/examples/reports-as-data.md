# Sorting reports and keeping results as data

[README](../../README.md) · [Report reference and schema](../reference.md#report)

Use hash mode when another piece of console code needs the numbers. Formatting is global,
and measurement methods return the block's value by default.

## Measure without printing a table

```ruby
require 'method_timer'

class ReportWork
  def wait = sleep(0.003)

  def allocate
    Array.new(1_000) { Object.new }
  end
end

MethodTimer.format = :hash
MethodTimer.install(ReportWork)
work = ReportWork.new

value = MethodTimer.run do
  work.wait
  work.allocate
  :done
end

first = MethodTimer.report(sort: :allocs, limit: 1, threshold: 0)
require 'pp'
pp first
```

`value` is still `:done`. Complete captured output on Ruby 4.0.9 (arm64 macOS), including
the installation notice on stderr and `pp first` on stdout. `run` itself prints no report:

```text
MethodTimer: instrumented 1 classes/modules under ReportWork (overhead 0.60µs per call).
{methods:
  {"ReportWork#allocate" =>
    {self_t: 7.100001676008105e-05,
     sql_t: 0.0,
     gc_t: 0.0,
     total_t: 7.100001676008105e-05,
     calls: 1,
     sql_calls: 0,
     allocs: 1007}},
 totals:
  {wall_t: 0.003851999994367361,
   ruby_t: 0.003842000034637749,
   sql_t: 0.0,
   gc_t: 0.0,
   calls: 2,
   sql_calls: 0,
   allocs: 1012,
   overhead_t: 1.1989999999059364e-06},
 rss: nil}
```

`first` contains:

- `methods`: one selected row, `ReportWork#allocate`, with raw numeric method metrics.
- `totals`: both calls, including the hidden `wait` method.
- `rss`: `nil`, because this run did not request memory sampling.

Use `threshold: 0` for all called methods, including those too fast for the default threshold.
All times are unrounded seconds; memory readings are bytes.

## Render the same saved measurement

```ruby
MethodTimer.format = :table
MethodTimer.report(sort: :allocs, limit: 1, threshold: 0)
```

Complete stderr from that saved measurement, without rerunning the workload:

```text
method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
ReportWork#allocate                                                 0.00007s   0.00000s   0.00000s   0.00007s          1          0         1007
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.00385s
  of which captured (sum of self ruby)                              0.00384s
  of which SQL (sum of self sql / calls)                                       0.00000s                                           0
  of which GC (sum of self gc)                                                            0.00000s
  of which instrumentation overhead (estimated)                     0.00000s  (2 calls x 0.60µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                    1012
------------------------------------------------------------------------------------------------------------------------------------------------
```

No work is run again. The table uses exactly the same timing and allocation data as the hash.
Sort keys are `:self`, `:total`, `:sql`, `:gc`, `:calls`, `:sql_calls` and `:allocs`, all
descending with a method-name tie breaker. Filtering and limiting never reduce the totals.

Do not sort on `self_t` to imitate the table's `self(ruby)` column: the raw `self_t` metric
includes SQL and GC. The `:self` sort subtracts both, and `totals[:ruby_t]` already excludes them.

## The next measurement replaces the saved one

```ruby
MethodTimer.format = :hash
MethodTimer.bench { 100.times { Object.new } }
latest = MethodTimer.report

first[:totals][:calls] # => 2, still the original profile
latest[:methods]      # => {}

MethodTimer.uninstall
MethodTimer.format = :table
```

The benchmark replaces the gem's internal snapshot, but does not mutate `first`.
It has only block-level totals: `wall_t`, `sql_t`, `gc_t`, `sql_calls` and `allocs`.
You may retain returned hashes yourself; MethodTimer does not keep a history.

Returned hashes are detached, so changing their nested metrics does not affect later reports.
`reset` and `uninstall` clear saved measurements but do not reset the configured format.
The explicit final assignment above leaves the console ready to print tables again.

For two comparable profiles, capture a report after each run rather than inspecting live
`stats` after a later benchmark or reset. See the [reference](../reference.md#stats-reset-and-uninstall).
