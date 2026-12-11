# MethodTimer

Find out where your Ruby code spends time and allocates objects, one method at a time.
MethodTimer reports self and total time, SQL time, GC time, calls and allocations, with
allocation-free wrappers and an estimate of its own overhead.

**For interactive consoles, not application code.** A production console is a valid place
to profile, but never call MethodTimer from request handlers or jobs. It patches classes
and keeps global, non-thread-safe state. Use a throwaway console session, then exit.

Requires **Ruby 3.4+**. No runtime dependencies. SQL is tracked automatically when
ActiveSupport notifications are loaded.

## Installation

Add the gem with `require: false`, so it is available in consoles without loading at app boot:

```ruby
# Gemfile
gem 'method_timer', require: false
```

If you only profile locally, put it in the development group instead. Run `bundle install`,
then load the gem in your console:

```ruby
require 'method_timer'
```

### Load automatically in Rails consoles

Keep this in `config/application.rb`. Rails runs the `console` hook only when a console
starts, not in the server, jobs or tests:

```ruby
# config/application.rb
module MyApp
  class Application < Rails::Application
    console do
      require 'method_timer' if Gem.loaded_specs.key?('method_timer')
    end
  end
end
```

The guard lets consoles start when the gem is not installed in that environment.
For a walkthrough using application models and SQL, see the [Rails console example](docs/examples/rails-console.md).

## A complete, ordinary Ruby example

No options, Rails or extra dependencies are needed. Paste this into a fresh Ruby console:

```ruby
require 'method_timer'

class NameFormatter
  def call(names)
    names.map { |name| normalize(name) }
  end

  private

  def normalize(name)
    name.strip.downcase.gsub(/\s+/, '-')
  end
end

names = Array.new(10_000) { |i| " Product #{i} " }

MethodTimer.install(NameFormatter)
slugs = MethodTimer.run { NameFormatter.new.call(names) }
MethodTimer.uninstall

slugs.first # => "product-0"
```

`install` wraps existing instance methods, including private helpers. `run` prints the
report to stderr and returns the block's value. `uninstall` removes the wrappers and clears
the measurements.

Complete stderr output captured on Ruby 4.0.9 (arm64 macOS). Timings, allocations and
row order can vary between runs; the table and footer below are not reformatted:

```text
MethodTimer: instrumented 1 classes/modules under NameFormatter (overhead 0.61µs per call).

method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
NameFormatter#call                                                  0.00655s   0.00000s   0.00000s   0.01182s          1          0            7
NameFormatter#normalize                                             0.00378s   0.00000s   0.00150s   0.00527s      10000          0        80003
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.01183s
  of which captured (sum of self ruby)                              0.01033s
  of which SQL (sum of self sql / calls)                                       0.00000s                                           0
  of which GC (sum of self gc)                                                            0.00150s
  of which instrumentation overhead (estimated)                     0.00607s  (10001 calls x 0.61µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                   80010
------------------------------------------------------------------------------------------------------------------------------------------------
```

Here, `normalize` creates most of the objects. `call` includes all helper calls in its
**total**, but not in its **self** time. The overhead estimate matters: timing 10,000 tiny
methods can cost more than their useful work.

For a larger workload and ways to reduce that cost, see the [CSV export walkthrough](docs/examples/plain-ruby.md).

## When you need more control

Select fewer methods, collect data instead of printing, and sort the saved report:

```ruby
MethodTimer.format = :hash
MethodTimer.install(NameFormatter, only: [:call])
MethodTimer.run { NameFormatter.new.call(names) }

data = MethodTimer.report(sort: :allocs, limit: 10, threshold: 0)
# data contains :methods, :totals and :rss

MethodTimer.uninstall
MethodTimer.format = :table
```

- `only:` reduces instrumentation overhead, not just the number of displayed rows.
- `singleton: true` also profiles class and module methods, including `extend`.
- `report` sorts by self Ruby time by default. Its limit and threshold never change totals.
- `format = :hash` suppresses automatic reports; `.report` returns data on demand.
  Only the last measurement is kept. Previously returned hashes stay independent.
- `run(rss: true)` and `bench(rss: true)` also sample process memory.

All options, defaults and hash fields are in the [API reference](docs/reference.md).

### Measure a block without method instrumentation

Use `bench` in a fresh console without `install`, for example to compare implementations:

```ruby
MethodTimer.bench { names.map { |name| name.strip.downcase } }
```

It reports wall time, GC, SQL and allocations, and still returns the block's value.
See [benchmarking and memory](docs/examples/benchmarking.md) for a complete comparison.

### Capture SQL and its call sites

For an invoice export that loads customer records, capture SQL alongside the usual benchmark:

```ruby
MethodTimer.format = :table
result = MethodTimer.bench(with_sql: true) { InvoiceExport.new.call }
result.sql_summary
```

Example stderr: `bench` prints the timing report, then `sql_summary` prints the grouped queries:

```text
wall                     0.010s
GC                       0.000s
SQL                      0.009s (6 queries)
allocations                 489
Count    SQL time    Max time  Location                            SQL
    3    0.00624s    0.00312s  /app/services/invoice_export.rb:42  SELECT "customers".* FROM "customers" WHERE "customers"."id" = $1 LIMIT $2
    2    0.00212s    0.00142s  /app/services/invoice_export.rb:56  SELECT "customers".* FROM "customers" WHERE "customers"."id" = $1 LIMIT $2
    1    0.00029s    0.00029s  /app/services/invoice_export.rb:37  SELECT "invoices".* FROM "invoices" LIMIT $1
```

The same customer query appears in two rows because it ran from two different lines.
`Max time` is the duration of the slowest individual call in each group.
Use `sql_queries` for the individual queries in execution order:

```ruby
result.sql_queries_count # => 6
result.sql_queries.first
# => { sql: 'SELECT "invoices".* FROM "invoices" LIMIT $1',
#      location: "/app/services/invoice_export.rb:37", duration: 0.00029 }

result.summary # The export's return value; also available as result.value
```

Switch to `:hash` to get the same grouped data without printing or running the export again:

```ruby
MethodTimer.format = :hash
result.sql_summary
```

Example return value:

```ruby
{
  queries: [
    { sql: 'SELECT "customers".* FROM "customers" WHERE "customers"."id" = $1 LIMIT $2',
      location: "/app/services/invoice_export.rb:42", count: 3, total_time: 0.00624, max_time: 0.00312 },
    { sql: 'SELECT "customers".* FROM "customers" WHERE "customers"."id" = $1 LIMIT $2',
      location: "/app/services/invoice_export.rb:56", count: 2, total_time: 0.00212, max_time: 0.00142 },
    { sql: 'SELECT "invoices".* FROM "invoices" LIMIT $1',
      location: "/app/services/invoice_export.rb:37", count: 1, total_time: 0.00029, max_time: 0.00029 }
  ]
}
```

To get a per-method profile alongside the SQL summary, use `run`:

```ruby
MethodTimer.format = :table
MethodTimer.install(InvoiceExport)
result = MethodTimer.run(with_sql: true) { InvoiceExport.new.call }
result.sql_summary
MethodTimer.uninstall
```

`run` prints the per-method report to stderr. Calling `result.sql_summary` then prints
the same SQL summary table shown above. Without `with_sql: true`, both `run` and `bench`
return the block's value directly. See [SQL capture](docs/reference.md#sql-capture) for filtering and overhead.

## Reading the columns

| Column | Meaning |
| --- | --- |
| `self(ruby)` | Own code, excluding instrumented callees, SQL and GC. |
| `self(sql)` | SQL run directly here, excluding instrumented callees. |
| `self(gc)` | GC time attributed directly here, excluding instrumented callees. |
| `total` | Wall time including callees; do not sum this column across methods. |
| `calls` / `sql calls` | Method calls / uncached, non-schema SQL events. |
| `allocs` | Objects allocated directly here, excluding instrumented callees. |

The run's wall time includes code outside instrumented methods and the profiler's overhead.
With ActiveSupport 7.2+, GC during SQL is counted only as GC; older versions cannot separate
that overlap. See [measurement semantics](docs/reference.md#measurement-semantics).

## Examples and reference

- [Plain Ruby: CSV export, allocations and overhead](docs/examples/plain-ruby.md)
- [Rails console: finding an N+1](docs/examples/rails-console.md)
- [Class methods, modules, `include`, `extend` and inheritance](docs/examples/class-and-module-methods.md)
- [Sorting, hashes and the last measurement](docs/examples/reports-as-data.md)
- [Benchmarking implementations and sampling memory](docs/examples/benchmarking.md)
- [Historical report from a real export](docs/examples/real-world-export.md)
- [Full API and limitations](docs/reference.md)
- [Release notes](CHANGELOG.md)

## Important limits

- Run one measurement at a time. Only the measuring thread's methods and SQL are recorded;
  GC, allocation and RSS counters are process-wide.
- Installation wraps methods that already exist. Later definitions and anonymous modules
  are not discovered. Inherited implementations need their defining owners installed too.
- To change an installed owner's method selection, call `uninstall` first.
- Uninstall leaves empty prepended modules in place because Ruby cannot un-prepend.
- The block executes normally: profiling does not sandbox or undo its side effects.

## Development

```sh
bundle install
bundle exec rspec
bundle exec rubocop
gem build method_timer.gemspec
```

See the [internal layout](docs/reference.md#development) before changing collection or reporting.

## License

MIT, see [LICENSE.txt](LICENSE.txt).
