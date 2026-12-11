# Changelog

## 0.3.0 - December 11, 2026

### Added

- Capture SQL with `run(with_sql: true)` and `bench(with_sql: true)`. The result exposes
  `sql_queries`, `sql_queries_count` and the block's return value as `value`. Each query
  includes its SQL text and, when available, the source file and line.
- SQL capture works with `rss: true` and preserves automatic table output in table mode.
  Without `with_sql: true`, both methods still return the block's value directly.
- Use `result.sql_summary` to find repeated SQL grouped by exact text and call site.
  Each group includes its total SQL time and slowest individual duration. The summary prints
  a table to stderr or returns a hash, depending on `MethodTimer.format`.
  `result.summary` is an alias for `result.value`.

## 0.2.0 - November 14, 2026

### Added

- Select instrumented methods with `install(..., only: [:call])`
- Profile class and module methods with `singleton: true`, including `extend`, `extend self`,
  `module_function`, and inherited implementations when their owners are installed
- Sort reports by timing, call counts or allocations, and limit displayed rows without reducing totals
- Choose `MethodTimer.format = :hash` for on-demand reports with method metrics, totals and optional RSS data
- Add detailed examples and an API reference, included in the gem package

### Fixed

- Remove constructor instrumentation silently on uninstall without changing the console's warning settings
- Preserve results for classes with overlapping short names across multiple installs
- Measure SQL with a monotonic clock and avoid counting GC twice with ActiveSupport 7.2+
- Exclude report output and cleanup from benchmark timing, GC and allocation measurements;
  finish RSS sampling before printing
- Ignore SQL from other threads during benchmarking
- Restore the original ActiveRecord logger on uninstall without overwriting a replacement logger

### Changed

- Keep one snapshot of the last run or benchmark; previously returned hashes remain independent
- Re-render saved measurements without collecting new data, keeping their labels and overhead calibration
- Clear saved measurements on reset or uninstall while preserving the configured report format
- Reorganize the README around a minimal Ruby example, retaining Rails console installation instructions

## 0.1.0 - October 17, 2026

- Initial release with per-method profiling, SQL and GC timing, call counts and allocations
- Add block benchmarking, optional RSS memory sampling and instrumentation overhead estimates
- Require Ruby 3.4+
