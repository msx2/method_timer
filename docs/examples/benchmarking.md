# Comparing implementations and sampling memory

[README](../../README.md) · [Benchmark reference](../reference.md#bench)

`bench` reports the block's wall time, GC, SQL and allocations without enabling per-method
recording. Use a fresh process without `install` so inactive wrappers do not add overhead.

## Compare the same workload

This standalone example creates its inputs before measurement and checks a few outputs
before comparing the two implementations:

```ruby
require 'method_timer'

titles = Array.new(200_000) { |i| "Hello World #{i}!" }
regexp_slug = ->(title) { title.downcase.gsub(/[^a-z0-9]+/, '-').delete_suffix('-') }
tr_slug = ->(title) { title.downcase.tr('^a-z0-9', '-').squeeze('-').delete_suffix('-') }

sample = titles.first(5)
raise 'Implementations disagree' unless sample.map(&regexp_slug) == sample.map(&tr_slug)

MethodTimer.bench { titles.map(&regexp_slug) }
MethodTimer.bench { titles.map(&tr_slug) }
```

Complete stderr captured on Ruby 4.0.9 (arm64 macOS), in the same process and order as above.
The first report is the regexp implementation; the second is the `tr` implementation:

```text
wall                     0.204s
GC                       0.034s
SQL                      0.000s (0 queries)
allocations             1600006

wall                     0.102s
GC                       0.023s
SQL                      0.000s (0 queries)
allocations             1800002
```

These are individual measurements, not a general speed claim. Compare `wall` for elapsed time,
`GC` for time spent collecting, and `allocations` for object creation. Lower allocation
counts can explain a wall-time improvement, but do not measure retained memory.

`bench` forces GC before timing; work and GC inside the block are included. Cleanup and
report rendering are excluded. By default it returns the original block value.
Inputs, warmup, cache state, retained results and execution order can all affect a comparison;
for stronger conclusions, repeat in fresh processes with equivalent setup.

## Sample process memory

```ruby
memory_result = MethodTimer.bench(rss: true) do
  strings = Array.new(100_000) { 'x' * 100 }
  sleep(1.1)
  strings.length
end
```

`memory_result` is `100_000`. The pause deliberately keeps the strings alive through a
sampling interval; it is part of this block's wall time, not a way to benchmark string creation.
Complete stderr from the same Ruby 4.0.9 session:

```text
wall                     1.115s
GC                       0.000s
SQL                      0.000s (0 queries)
allocations              200006

  RSS start                                                           66.9MB
  RSS peak (sampled every 1s)                                         67.6MB
  RSS end                                                             67.6MB
  RSS growth (peak - start)                                          784.0KB
```

The low growth here follows earlier allocation-heavy benchmarks in the same process:
the Ruby heap already had memory available. This is not a retained-size estimate for the strings.

The child process samples every second. A short-lived spike can be missed, and RSS includes
the entire process, not just Ruby objects. Start and end samples are included in the peak.
Sampling itself does not allocate in the measured Ruby process.

To collect these readings without printing, choose `MethodTimer.format = :hash` before the
benchmark and then call `.report`; `report[:rss]` contains byte counts. See
[reports as data](reports-as-data.md).

## Avoid misleading results

- Do not compare an instrumented `run` directly with an uninstrumented `bench` as a code optimization.
- Do not put fixture creation in just one candidate's measured block.
- Both candidates execute normally; repeating a benchmark can repeat writes or external calls.
- SQL is optional and counts only events from the measuring thread; query caching can change counts.
- GC, allocations and RSS are process-wide, so background activity can contaminate results.
- Run one measurement at a time. Each replaces the saved report, so capture hashes if you need both results.
