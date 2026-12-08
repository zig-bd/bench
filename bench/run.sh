#!/usr/bin/env bash
# Runs the benchmarks with only bash and Docker; results go to app/results.zon.
#
#   bash bench/run.sh [framework...]
#   bash bench/run.sh --merge
#
# Env: BENCH_SCENARIOS=text,json  BENCH_PLATFORM=linux-x86_64  BENCH_SKIP_BUILD=1
set -euo pipefail
cd "$(dirname "$0")/.."

network=zig_web_bench
docker network inspect "$network" >/dev/null 2>&1 || docker network create "$network" >/dev/null
[ -n "${BENCH_SKIP_BUILD:-}" ] || docker build -t zig_web_bench-bencher -f bench/docker/Dockerfile .

docker run --rm --init --privileged --cpus 2 --memory 4g \
  --network "$network" \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v "$PWD:/repo" \
  -e BENCH_NETWORK="$network" -e BENCH_SCENARIOS -e BENCH_PLATFORM -e BENCH_SKIP_BUILD \
  zig_web_bench-bencher "$@"
