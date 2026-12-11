# API reference

[README](../README.md) · [Examples](../README.md#examples-and-reference)

MethodTimer is a console profiler with global configuration and one saved measurement.
It requires Ruby 3.4+ and has no runtime dependencies. The Ruby version floor keeps the
argument-forwarding wrappers allocation-free.

## `install`

Start with just the namespace you want to investigate; no options are required:

```ruby
MethodTimer.install(MyApp::Billing)
```

The root is a class or namespace. Installation discovers classes under it and wraps existing
instance methods at their defining owners, including named modules mixed directly into those
classes. It does not automatically instrument external superclasses.

For example, the call above covers instance methods of `MyApp::Billing::MonthlyRun`,
`MyApp::Billing::InvoiceExport` and other classes already defined under that namespace.
It does not include their class methods by default. The namespace and classes must already
exist in your console; see the [complete CSV example](examples/plain-ruby.md) for a runnable setup.

### Common ways to install

These are alternative scopes, using your application's existing constants. Call
`MethodTimer.uninstall` before trying a different scope so earlier wrappers do not stay active.

**One class, including its private helpers:**

```ruby
MethodTimer.install(MyApp::Billing::MonthlyRun)
```

**Several specific classes instead of the whole namespace:**

```ruby
MethodTimer.install(MyApp::Billing::MonthlyRun)
MethodTimer.install(MyApp::Billing::InvoiceExport)
```

Both installs remain active together; one `MethodTimer.uninstall` removes both.

**Only entry points, without wrapping every helper:**

```ruby
MethodTimer.install(MyApp::Billing, only: [:call])
```

Helpers still execute, but their work belongs to the selected caller rather than separate rows.

**Class and module methods as well as instance methods:**

```ruby
MethodTimer.install(MyApp::Billing, singleton: true)
```

To select only methods named `call` on both paths, combine `singleton: true` with `only: [:call]`.
See the [class and module example](examples/class-and-module-methods.md) for owner labels and inheritance.

**Full namespace labels and unchanged SQL logging:**

```ruby
MethodTimer.install(MyApp::Billing, strip_root: false, silence_sql: false)
```

This keeps labels such as `MyApp::Billing::MonthlyRun#call` and leaves the current
ActiveRecord logger untouched.

### Options and behavior

| Option | Default | Meaning |
| --- | --- | --- |
| `only:` | `nil` | Array of method-name symbols; `nil` selects all, `[]` selects none. |
| `singleton:` | `false` | Also wrap singleton methods on classes and modules, and named modules they extend. |
| `strip_root:` | `true` | Remove the common namespace from method labels. |
| `silence_sql:` | `true` | Set `ActiveRecord::Base.logger` to `nil`, if ActiveRecord is loaded. |

`only:` applies to public, protected and private methods, including singleton methods.
Missing names are skipped. Unselected methods do not get wrappers, so their time belongs
to any selected caller rather than a separate row. Other `only:` types raise `ArgumentError`.

Direct instance methods use `Service#call`; direct singleton methods use `Service.call`.
`module_function` copies use `Tools.call`. Named mixin implementations keep their
`Mixin#call` owner label, including `extend self`.

A mixin shared by `include` and `extend` is instrumented once, with shared call counts.
`super` is measured separately at each installed owner it reaches. See the
[class and module walkthrough](examples/class-and-module-methods.md).

You can install unrelated roots together. Existing owners keep their first selection:
uninstall before changing that filter. A later install with `singleton: true` can add
previously uninstrumented singleton owners without duplicating instance wrappers.
Discovery reads constants and can trigger autoloading.

The original SQL logger is saved across repeated installs. `uninstall` restores it only
if the current logger is still `nil`, leaving a replacement logger untouched.

## `run`

```ruby
result = MethodTimer.run(rss: true) { thing_to_profile }
```

Resets previous counters, forces GC before timing, then profiles the block on its current
thread. Returns the block's value by default. Existing instrumentation stays installed between runs.

- With the default `format = :table`, prints a method report to stderr on exit.
- With `format = :hash`, saves the measurement without rendering a report.
- `rss: false` is the default. `rss: true` additionally samples process memory.
- `with_sql: true` additionally returns [captured SQL](#sql-capture) alongside the block's value.
- Exceptions propagate normally. Measurements for a block that raises are still saved,
  and table mode still attempts to print them.

The wall time includes the block and its instrumentation overhead, but excludes initial
GC, final RSS collection, SQL unsubscription and report output.

## `bench`

```ruby
result = MethodTimer.bench(rss: true) { thing_to_measure }
```

Measures wall time, GC time, same-thread SQL and process-wide allocations without enabling
per-method recording. Returns the block's value by default. It resets prior counters and replaces
the saved measurement; its method map is empty.

Like `run`, it forces GC before measurement, supports `rss:` and `with_sql:`, prints only in table mode,
and preserves exceptions. End counters are captured before cleanup and rendering.
For comparisons, use a fresh process without installed wrappers; already-installed wrappers
still perform their inactive thread check during `bench`.

## SQL capture

`with_sql: true` returns a result with `value` (the block's return value),
also available as `summary`, plus `sql_queries_count` and `sql_queries`. The list contains one
`{ sql:, location:, duration: }` entry per captured query, in order, including repeated statements.
The `duration` is the same SQL timing used by the report, in seconds. The `location` is a
best-effort `file:line` outside Active Record, Active Support, Active Model and MethodTimer,
or `nil` if no frame can be identified.

`sql_summary` groups entries by exact SQL text and location, sorted by descending count.
The same SQL from different locations appears in separate groups. The summary is computed
on demand, outside the measurement, using the current `MethodTimer.format`:

- `:table` prints the count, total SQL time, maximum SQL time, location and SQL columns
  to stderr as soon as you call `result.sql_summary`. Newlines and tabs in SQL are escaped in the table.
- `:hash` returns `{ queries: [...] }` without printing, with one
  `{ sql:, location:, count:, total_time:, max_time: }` per group. `total_time` is the sum of query durations
  and `max_time` is the slowest individual duration, both in seconds.

Both `run` and `bench` collect uncached, non-schema queries from the measuring thread,
including queries outside instrumented methods. Without SQL notifications the list is
empty. The list is available on the result regardless of report format. Capturing SQL
and stack locations adds time and allocations to the measurement, so it is off by default.
Use `with_sql: true, rss: true` to capture SQL and sample memory in the same measurement.

## `format`

```ruby
MethodTimer.format = :hash
MethodTimer.run { thing_to_profile }
data = MethodTimer.report

MethodTimer.format = :table
MethodTimer.report
```

Only `:table` and `:hash` are accepted; other values raise `ArgumentError`.
Set the format before measuring. It controls rendering, not collection or block return values.
It may be changed afterward to render the same saved measurement differently.
Installation notices are independent of the report format.

## `report`

```ruby
MethodTimer.report(sort: :allocs, limit: 20, threshold: 0)
```

Renders the last `run` or `bench`, not a new measurement. In table mode it prints to stderr;
in hash mode it returns the structure below without printing.

| Option | Default | Meaning |
| --- | --- | --- |
| `sort:` | `:self` | Sort by self Ruby time, total time, SQL, GC, calls, SQL calls or allocations. |
| `limit:` | `nil` | At most this many methods; a non-negative integer or `nil` for all. |
| `threshold:` | `0.001` | Hide methods with total time below this many seconds. |

Sort keys: `:self`, `:total`, `:sql`, `:gc`, `:calls`, `:sql_calls`, `:allocs`.
All sort descending; equal values use the method name. Unknown sort keys and invalid limits
raise `ArgumentError` before anything is printed.

The threshold is applied before the limit. `limit: 0` leaves only totals.
Selection affects both formats' method rows, never their totals. It has no effect on
collection overhead. Pass `threshold: 0` when the hash should include tiny methods too.

### Hash structure

This is an actual returned hash from the [reports-as-data example](examples/reports-as-data.md),
captured on Ruby 4.0.9. The example also shows its table rendering from the same measurement:

```ruby
{
  methods: {
    'ReportWork#allocate' => {
      self_t: 7.100001676008105e-05, sql_t: 0.0, gc_t: 0.0,
      total_t: 7.100001676008105e-05, calls: 1, sql_calls: 0, allocs: 1007
    }
  },
  totals: {
    wall_t: 0.003851999994367361, ruby_t: 0.003842000034637749, sql_t: 0.0, gc_t: 0.0,
    calls: 2, sql_calls: 0, allocs: 1012, overhead_t: 1.1989999999059364e-06
  },
  rss: nil
}
```

- All times are unrounded seconds; RSS values are bytes.
- Per-method `self_t` includes SQL and GC. Self Ruby time is `self_t - sql_t - gc_t`.
- `total_t` includes instrumented callees; `calls`, SQL and allocations on a row do not.
- Profile totals sum every captured method's self metrics and counts, even when rows are hidden.
  `wall_t` is the whole block's wall time; `overhead_t` is the estimated wrapper overhead.
- Benchmark totals have only `wall_t`, `sql_t`, `gc_t`, `sql_calls` and `allocs`; `methods` is `{}`.
- `rss` is `nil` without `rss: true`; otherwise it has `:start`, `:peak` and `:end` byte readings.
  Unavailable requested readings can be `nil` within the hash.

Only one internal measurement is kept. New measurements replace it; returned hashes are
detached and may be edited without changing the saved data. Labels and overhead calibration
are captured at measurement end, so installing another root does not change an old report.
Before a measurement, or after `reset` / `uninstall`, reporting yields an empty profile.

## `stats`, `reset` and `uninstall`

- `stats` returns the live, unfiltered per-method counters, using the same fields as
  `report[:methods]`. Its labels reflect the current installation's common namespace.
  It does not include wall time or RSS. `bench`, `reset` and `uninstall` clear these counters.
- `reset` clears counters and the saved measurement, but keeps wrappers installed.
- `uninstall` removes every added method wrapper, clears measurements and restores the SQL
  logger as described above. It returns the number of instrumented owners cleared, including
  mixins and singleton classes. Ruby leaves the emptied prepended modules in the ancestor chain.
- Both reset operations keep the configured `format`.

## Measurement semantics

| Report column | Meaning |
| --- | --- |
| `self(ruby)` | Own wall time minus instrumented callees, SQL and GC. |
| `self(sql)` | SQL attributed directly to this frame, not instrumented children. |
| `self(gc)` | GC attributed directly to this frame, not instrumented children. |
| `total` | Inclusive wall time, including called methods. |
| `calls` | Completed wrapper invocations, including those unwinding an exception. |
| `sql calls` | Uncached, non-schema `sql.active_record` notifications. |
| `allocs` | Allocations attributed directly to this frame, not instrumented children. |

`run` attributes SQL only while an instrumented method is active; `bench` counts SQL anywhere
in its block. Both ignore SQL from other threads. Timings use monotonic clocks.
With ActiveSupport 7.2+, GC inside a SQL event is excluded from SQL time and counted only as
GC. Older versions expose no per-event GC duration, so SQL and GC can overlap and self Ruby
time can consequently be negative.

Wall time includes uninstrumented code and all profiler overhead. The sum of the self columns
describes captured work, not necessarily the whole block: wrapper bookkeeping and work outside
timed frames also take time. Never sum the inclusive `total` column to estimate overall time.

The overhead estimate is calibrated during installation. It is not automatically subtracted,
and is not an exact correction for individual methods. Narrow the instrumented scope if this
estimate dominates the result; use `bench` for an uninstrumented comparison.

RSS is the process's resident memory, not object counts or retained Ruby heap size.
A child `sh` process samples it every second, using `/proc` on Linux or `ps` elsewhere.
Sampling adds no allocation or GC work to the measured Ruby process, but may miss short-lived
memory spikes. Start and end readings are included when calculating the reported peak.

## Limitations

- Console use only; global state is not safe for overlapping measurements.
- Only the measuring thread's methods are recorded. GC, allocations and RSS remain process-wide.
- Installation is a snapshot of existing methods; later definitions are not wrapped.
  Rails attribute readers may be generated lazily after installation.
- Anonymous mixins are skipped. External inherited owners must be installed explicitly.
- Lambdas and blocks are not separate method rows; their work belongs to the calling frame.
- Profiling does not sandbox the block, roll back writes, or make destructive code safe.

## Development

The modules are extended onto `MethodTimer` and share its state:

- `lib/method_timer.rb`: block measurement, saved snapshot and format default.
- `instrumenter.rb`: discovery, owner labels, wrappers and overhead calibration.
- `recorder.rb`: per-depth arrays, self / inclusive counters, reset and raw stats.
- `reporter.rb`: sorting, selection, hash assembly and table rendering.
- `sql.rb`: optional ActiveSupport subscriptions.
- `memory.rb`: RSS reads and child-process sampling.

Specs live under `spec/`; `spec/method_timer_spec.rb` exercises block APIs end to end.
Wrappers must stay allocation-free while recording, not just while inactive.
