# Historical report: a real application export

[README](../../README.md) · [CSV walkthrough](plain-ruby.md) · [Measurement semantics](../reference.md#measurement-semantics)

This report came from real application work and was included in the original README.
It is preserved verbatim below, not regenerated with the current release. The original
already omitted rows with `...`; the missing rows and the application's source code are
not available here. The Ruby version and environment were not recorded with this excerpt.
For a complete runnable export and current, unabridged reports, see the [CSV walkthrough](plain-ruby.md).

```text
method                        self(ruby)  self(sql)   self(gc)      total      calls  sql calls       allocs
------------------------------------------------------------------------------------------------------------
Supply#build_csv               36.52825s  21.26017s   4.77200s  86.66200s          1         27     52580175
Supply#build_row               22.22469s   0.00000s   0.09000s  24.03738s    4865224          0      4918938
...
------------------------------------------------------------------------------------------------------------
TOTAL (wall time of run block)                                             163.27384s
  of which captured (sum of self ruby)           101.23146s
  of which SQL (sum of self sql / calls)                    49.77568s                                    250
  of which GC (sum of self gc)                                         12.26600s
  of which instrumentation overhead (estimated)  31.75190s  (43720945 calls x 0.73µs, counted in callers' self)
  total allocations (sum of self allocs)                                                           112497459
```

## What this exposed

- `Supply#build_csv` directly allocated 52,580,175 objects and spent 21.26017 seconds in
  SQL across 27 queries. Its inclusive total also contains instrumented child work.
- `Supply#build_row` was called 4,865,224 times. It had no direct SQL, but created
  4,918,938 objects: a repeated Ruby/allocation path rather than a direct-query hotspot.
- The full run recorded 250 SQL calls, 12.266 seconds of GC and 112,497,459 allocations.
  These totals include the omitted methods; they cannot be reconstructed from the two visible rows.
- With 43,720,945 instrumented calls, the estimated profiler overhead was 31.75190 seconds.
  That cost is included in measured time, not subtracted automatically. Narrow instrumentation
  before drawing conclusions about tiny methods, and use `bench` in a fresh process for an
  uninstrumented comparison.

The report is evidence of one workload, not a performance guarantee or a reproducible
benchmark. No missing application code, rows or measurements have been invented.
