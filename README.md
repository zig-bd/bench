### Zig Web Server Libraries Benchmark

Benchmarks Zig web server libraries for performance.

### Run

```bash
bash bench/run.sh              # all frameworks
bash bench/run.sh httpz zzz    # specific frameworks
```

Results will be written to `app/results.zon`.

### Adding new benchmarks

1. Create `frameworks/<name>/` that has endpoints similar to an existing one like.
2. Put catalog metadata in `build.zig.zon` under `.meta` following existing examples.  
3. Smoke-test: `bash bench/run.sh <name>`

Set `.disabled = true` in `.meta` to skip a framework, `.privileged = true` if it needs io_uring, and `.unsupported_scenarios = .{ "upload" }` for scenarios it has no built-in support for.
