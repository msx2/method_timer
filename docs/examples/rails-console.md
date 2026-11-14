# Rails console: finding an N+1

[README and console installation](../../README.md#installation) · [API reference](../reference.md)

Use your application's `rails console`, never code that serves requests or runs jobs.
The following assumes an `Invoice` model with a `customer` association. Adapt those names
to your application. It only reads existing records; it does not create tables or fixtures.

## Reproducing the captured reports without an application

The reports below are real captures on Ruby 4.0.9, ActiveRecord / ActiveSupport 8.1.4,
SQLite3 gem 2.10.2, arm64 macOS. They used 100 invoices, each with a different customer,
in an isolated in-memory database, not a production application.

To reproduce that dataset, start a **fresh plain Ruby process, not your application's console**,
with `activerecord`, `sqlite3` and `method_timer` installed. Run this setup before the profiling
code below. It replaces the process's ActiveRecord connection, so do not paste it into an
existing application session:

```ruby
require 'active_record'
require 'sqlite3'

ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
ActiveRecord::Schema.define do
  create_table(:customers) { |t| t.string :name }
  create_table(:invoices) { |t| t.references :customer }
end

class Customer < ActiveRecord::Base
end

class Invoice < ActiveRecord::Base
  belongs_to :customer
end

100.times do |i|
  Invoice.create!(customer: Customer.create!(name: "Customer #{i}"))
end
```

In an existing Rails console, skip this setup and use your own models and records instead.
Counts and timings will depend on your data and query-cache state.

## Keep queries inside the measured method

Passing a lazy relation to the export lets its initial load happen inside `call`.
Loading records before `run` would exclude those initial queries from the measurement.

```ruby
require 'method_timer'

class ConsoleInvoiceExport
  def call(scope)
    scope.map { |invoice| row(invoice) }
  end

  private

  def row(invoice)
    [invoice.id, invoice.customer.name]
  end
end

exporter = ConsoleInvoiceExport.new
MethodTimer.install(ConsoleInvoiceExport)
MethodTimer.install(Invoice, only: [:customer])
rows = MethodTimer.run { exporter.call(Invoice.order(:id).limit(100)) }
MethodTimer.report(sort: :sql_calls, threshold: 0)
```

Complete profiling stderr: first the automatic `run` table, then
`report(sort: :sql_calls, threshold: 0)` for the same measurement:

```text
MethodTimer: instrumented 1 classes/modules under ConsoleInvoiceExport (overhead 0.60µs per call).
MethodTimer: instrumented 1 classes/modules under Invoice (overhead 0.60µs per call).

method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
Invoice::GeneratedAssociationMethods#customer                       0.00703s   0.00070s   0.00000s   0.00774s        100        100        13646
ConsoleInvoiceExport#call                                           0.00032s   0.00008s   0.00000s   0.00837s          1          1         1055
ConsoleInvoiceExport#row                                            0.00024s   0.00000s   0.00000s   0.00797s        100          0          214
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.01204s
  of which captured (sum of self ruby)                              0.00759s
  of which SQL (sum of self sql / calls)                                       0.00078s                                         101
  of which GC (sum of self gc)                                                            0.00000s
  of which instrumentation overhead (estimated)                     0.00012s  (201 calls x 0.60µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                   14915
------------------------------------------------------------------------------------------------------------------------------------------------

method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
Invoice::GeneratedAssociationMethods#customer                       0.00703s   0.00070s   0.00000s   0.00774s        100        100        13646
ConsoleInvoiceExport#call                                           0.00032s   0.00008s   0.00000s   0.00837s          1          1         1055
ConsoleInvoiceExport#row                                            0.00024s   0.00000s   0.00000s   0.00797s        100          0          214
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.01204s
  of which captured (sum of self ruby)                              0.00759s
  of which SQL (sum of self sql / calls)                                       0.00078s                                         101
  of which GC (sum of self gc)                                                            0.00000s
  of which instrumentation overhead (estimated)                     0.00012s  (201 calls x 0.60µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                   14915
------------------------------------------------------------------------------------------------------------------------------------------------
```

`sql.active_record` notifications fill the SQL columns automatically. This capture recorded
one invoices query and 100 uncached customer queries through the named association-reader
module. Repeated customers, query caching, empty data or callbacks can change the numbers.
Cached queries and `SCHEMA` events are excluded. Wall time also includes work outside the
instrumented frames, such as constructing the relation before entering `call`.

Look for many SQL calls on the association reader. Time charged to an instrumented child is
excluded from its caller's self columns, so `ConsoleInvoiceExport#row` need not carry the SQL
itself for an N+1 to be present.

## Compare with eager loading

Pass a fresh relation and keep preloading inside the same export call:

```ruby
preloaded_rows = MethodTimer.run do
  exporter.call(Invoice.includes(:customer).order(:id).limit(100))
end
MethodTimer.report(sort: :sql_calls, threshold: 0)
MethodTimer.uninstall
```

Complete stderr, again showing the automatic table followed by the unfiltered SQL-call view:

```text
method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
ConsoleInvoiceExport#call                                           0.00289s   0.00013s   0.00000s   0.00323s          1          2         3470
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.00328s
  of which captured (sum of self ruby)                              0.00310s
  of which SQL (sum of self sql / calls)                                       0.00013s                                           2
  of which GC (sum of self gc)                                                            0.00000s
  of which instrumentation overhead (estimated)                     0.00012s  (201 calls x 0.60µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                    3670
------------------------------------------------------------------------------------------------------------------------------------------------

method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
ConsoleInvoiceExport#call                                           0.00289s   0.00013s   0.00000s   0.00323s          1          2         3470
ConsoleInvoiceExport#row                                            0.00015s   0.00000s   0.00000s   0.00021s        100          0          200
Invoice::GeneratedAssociationMethods#customer                       0.00006s   0.00000s   0.00000s   0.00006s        100          0            0
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.00328s
  of which captured (sum of self ruby)                              0.00310s
  of which SQL (sum of self sql / calls)                                       0.00013s                                           2
  of which GC (sum of self gc)                                                            0.00000s
  of which instrumentation overhead (estimated)                     0.00012s  (201 calls x 0.60µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                    3670
------------------------------------------------------------------------------------------------------------------------------------------------
```

The default threshold hides the now-cheap row and association methods in the first table,
but the second proves they still ran 100 times each. Association SQL fell to zero; both
remaining queries belong to `ConsoleInvoiceExport#call`.

Typically this replaces many association queries with the invoices query and a customer
preload query, attributed to `ConsoleInvoiceExport#call`. Association-reader SQL counts
should fall. Do not move `to_a` outside the profiled block and then mistake unmeasured
preloading work for a free optimization.

Each run replaces the saved report. To keep data for both runs, use the
[hash reporting workflow](reports-as-data.md) and save each returned hash before the next run.

## What to watch

- SQL logging is silenced by setting `ActiveRecord::Base.logger = nil` during installation.
  `uninstall` restores the original logger if it is still `nil`; a replacement logger is kept.
  Use `silence_sql: false` if you want to keep the current logger.
- With ActiveSupport 7.2+, GC during SQL is excluded from SQL time and appears only as GC.
  Older versions cannot separate that overlap.
- Attribute readers may be defined lazily after `install`; association readers are a different,
  named-module path and are included when present at installation time.
- A class-method service needs `singleton: true`. Inherited implementations need their
  defining owner installed, not just the leaf class.
- Queries from other threads are not counted. GC, allocations and RSS remain process-wide.
- The block runs normally. Profiling does not roll back writes, so inspect application service
  behavior before invoking it against production data. Exit the throwaway console afterward.
