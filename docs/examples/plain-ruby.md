# Plain Ruby: finding the cost of an export

[README](../../README.md) · [API reference](../reference.md)

This larger version of the README example exports 50,000 orders with five items each.
It shows why many cheap calls can make instrumentation itself expensive.
The original CSV example is retained here. The separate
[historical application report](real-world-export.md) preserves the real-work excerpt too.
All current outputs below were captured on Ruby 4.0.9, CSV 3.3.5, arm64 macOS,
in one process following the code in order. Tables and footers are unabridged;
timings and allocations vary between runs.

## Setup

This example uses the separate `csv` gem. If you use Bundler, declare it in your application's
Gemfile as well as MethodTimer; Ruby 3.4+ does not make it automatically available to a bundle:

```ruby
# Gemfile
gem 'csv'
gem 'method_timer', require: false
```

Run `bundle install`, then paste the following into a fresh console. Nothing is written to disk;
the export is an in-memory string. The prices and tax are just sample data, not financial guidance.

## Profile the whole namespace

```ruby
require 'csv'
require 'method_timer'

module Shop
  Order = Struct.new(:id, :customer, :items)
  Item = Struct.new(:name, :price, :quantity)

  class PriceCalculator
    TAX = 0.23

    def total(order) = order.items.sum { |item| line_total(item) }

    private

    def line_total(item) = (item.price * item.quantity * (1 + TAX)).round(2)
  end

  class CsvExport
    def initialize(orders) = @orders = orders

    def call
      CSV.generate do |csv|
        csv << %w[id customer total]
        @orders.each { |order| csv << row(order) }
      end
    end

    private

    def row(order) = [order.id, order.customer.upcase, calculator.total(order)]

    def calculator = @calculator ||= PriceCalculator.new
  end
end

orders = Array.new(50_000) do |i|
  Shop::Order.new(i, "customer #{i}", Array.new(5) { |n| Shop::Item.new("item #{n}", 9.99, n + 1) })
end

MethodTimer.install(Shop)
csv = MethodTimer.run { Shop::CsvExport.new(orders).call }
broad_calls = MethodTimer.stats.values.sum { |stats| stats[:calls] }
```

Data creation is outside the measured block. The export result remains in `csv`; MethodTimer
does not replace it with a report.

Complete stderr:

```text
MethodTimer: instrumented 4 classes/modules under Shop (overhead 0.62µs per call).

method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
PriceCalculator#line_total                                          0.28903s   0.00000s   0.00000s   0.34740s     250000          0           12
PriceCalculator#total                                               0.16870s   0.00000s   0.00000s   0.52206s      50000          0           10
CsvExport#row                                                       0.11930s   0.00000s   0.00766s   0.66412s      50000          0       150014
CsvExport#call                                                      0.08534s   0.00000s   0.00000s   0.74946s          1          0       250127
Item#price                                                          0.03083s   0.00000s   0.00000s   0.03083s     250000          0            3
Item#quantity                                                       0.02754s   0.00000s   0.00000s   0.02754s     250000          0            2
Order#items                                                         0.00596s   0.00000s   0.00000s   0.00596s      50000          0            2
CsvExport#calculator                                                0.00527s   0.00000s   0.00000s   0.00527s      50000          0            7
Order#customer                                                      0.00512s   0.00000s   0.00000s   0.00512s      50000          0            2
Order#id                                                            0.00470s   0.00000s   0.00000s   0.00470s      50000          0            3
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.74947s
  of which captured (sum of self ruby)                              0.74180s
  of which SQL (sum of self sql / calls)                                       0.00000s                                           0
  of which GC (sum of self gc)                                                            0.00766s
  of which instrumentation overhead (estimated)                     0.65463s  (1050002 calls x 0.62µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                  400185
------------------------------------------------------------------------------------------------------------------------------------------------
```

`Struct` accessors are real methods, so profiling `Shop` includes them. The complete run has
1,050,002 instrumented calls. Check the footer's estimated overhead before treating every
large `self(ruby)` value as useful application work.

Sort another view without rerunning:

```ruby
MethodTimer.report(sort: :allocs, limit: 5, threshold: 0)
```

Complete stderr, showing five rows but retaining totals for all 1,050,002 calls:

```text
method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
CsvExport#call                                                      0.08534s   0.00000s   0.00000s   0.74946s          1          0       250127
CsvExport#row                                                       0.11930s   0.00000s   0.00766s   0.66412s      50000          0       150014
PriceCalculator#line_total                                          0.28903s   0.00000s   0.00000s   0.34740s     250000          0           12
PriceCalculator#total                                               0.16870s   0.00000s   0.00000s   0.52206s      50000          0           10
CsvExport#calculator                                                0.00527s   0.00000s   0.00000s   0.00527s      50000          0            7
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.74947s
  of which captured (sum of self ruby)                              0.74180s
  of which SQL (sum of self sql / calls)                                       0.00000s                                           0
  of which GC (sum of self gc)                                                            0.00766s
  of which instrumentation overhead (estimated)                     0.65463s  (1050002 calls x 0.62µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                  400185
------------------------------------------------------------------------------------------------------------------------------------------------
```

The price calculations create relatively few objects. The row and CSV generation paths
allocate arrays and strings; these are more useful places to investigate allocation volume.
Actual allocation totals, GC pauses and timings depend on the Ruby version and process.

## Narrow the scope before drawing conclusions

Remove the original wrappers first. Reinstalling selected classes without uninstalling would
leave the earlier `Struct` instrumentation active.

```ruby
MethodTimer.uninstall
MethodTimer.install(Shop::CsvExport)
MethodTimer.install(Shop::PriceCalculator)
narrow_csv = MethodTimer.run { Shop::CsvExport.new(orders).call }
narrow_calls = MethodTimer.stats.values.sum { |stats| stats[:calls] }
```

Complete stderr, including uninstalling the previous scope and installing the narrower one:

```text
MethodTimer: instrumented 1 classes/modules under Shop::CsvExport (overhead 0.61µs per call).
MethodTimer: instrumented 1 classes/modules under Shop::PriceCalculator (overhead 0.60µs per call).

method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
PriceCalculator#total                                               0.14170s   0.00000s   0.00000s   0.18216s      50000          0            7
CsvExport#call                                                      0.08192s   0.00000s   0.00000s   0.33683s          1          0       250047
CsvExport#row                                                       0.06598s   0.00000s   0.00000s   0.25492s      50000          0       150010
PriceCalculator#line_total                                          0.04046s   0.00000s   0.00000s   0.04046s     250000          0            4
CsvExport#calculator                                                0.00677s   0.00000s   0.00000s   0.00677s      50000          0            3
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.33685s
  of which captured (sum of self ruby)                              0.33684s
  of which SQL (sum of self sql / calls)                                       0.00000s                                           0
  of which GC (sum of self gc)                                                            0.00000s
  of which instrumentation overhead (estimated)                     0.24148s  (400002 calls x 0.60µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                  400074
------------------------------------------------------------------------------------------------------------------------------------------------
```

This performs the same export with 400,002 instrumented calls rather than 1,050,002.
The `Item` and `Order` rows disappear because those methods are no longer wrapped.
Their work still contributes to their instrumented callers.

If you only need the export's inclusive cost, select its entry point:

```ruby
MethodTimer.uninstall
MethodTimer.install(Shop::CsvExport, only: [:call])
selected_csv = MethodTimer.run { Shop::CsvExport.new(orders).call }
selected_calls = MethodTimer.stats.values.sum { |stats| stats[:calls] }
MethodTimer.uninstall
```

Complete stderr:

```text
MethodTimer: instrumented 1 classes/modules under Shop::CsvExport (overhead 0.62µs per call).

method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
CsvExport#call                                                      0.08137s   0.00000s   0.00000s   0.08137s          1          0       400050
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.08138s
  of which captured (sum of self ruby)                              0.08137s
  of which SQL (sum of self sql / calls)                                       0.00000s                                           0
  of which GC (sum of self gc)                                                            0.00000s
  of which instrumentation overhead (estimated)                     0.00000s  (1 calls x 0.62µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                  400050
------------------------------------------------------------------------------------------------------------------------------------------------
```

Now there is one instrumented call. Helper work is included in `CsvExport#call`'s self time.
All three exports should be identical; the different scopes change observation cost, not the
export's business logic. To compare implementations without wrappers, use a fresh process
and [`bench`](benchmarking.md).

## Profiling another gem

If your application already loads CSV, you can also profile its named classes:

```ruby
MethodTimer.install(CSV)
MethodTimer.run { CSV.generate { |output| 1_000.times { |i| output << [i, 'x'] } } }
MethodTimer.uninstall
```

Complete stderr. The default threshold hides methods shorter than one millisecond;
the footer still includes their calls and allocations:

```text
MethodTimer: instrumented 16 classes/modules under CSV (overhead 0.60µs per call).

method                                                            self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------------------------------------------
CSV::Writer#<<                                                      0.00245s   0.00000s   0.00000s   0.00391s       1000          0         3011
CSV#<<                                                              0.00114s   0.00000s   0.00000s   0.00524s       1000          0            8
------------------------------------------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                                                       0.00585s
  of which captured (sum of self ruby)                              0.00526s
  of which SQL (sum of self sql / calls)                                       0.00000s                                           0
  of which GC (sum of self gc)                                                            0.00000s
  of which instrumentation overhead (estimated)                     0.00480s  (8022 calls x 0.60µs, counted in callers' self)
  total allocations (sum of self allocs)                                                                                                    4151
------------------------------------------------------------------------------------------------------------------------------------------------
```

Only methods already loaded at installation time are wrapped. Warm up a lazy library first
if it defines classes or methods on first use, then install it. Broad instrumentation of
another gem can have substantial overhead, just like broad instrumentation of application code.
