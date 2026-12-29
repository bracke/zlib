#!/bin/sh
# Run in a separate Linux checkout to keep release and development profiles apart.
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
alr --non-interactive build --release -- --subdirs=stack_audit -cargs:Ada -fstack-usage -fcallgraph-info=su,da
for project in tools/heap_audit/heap.gpr tools/stack_audit/audit.gpr; do
    alr exec -- gprbuild -P "$project" -p --subdirs=stack_audit -cargs:Ada -fstack-usage -fcallgraph-info=su,da
done
probe=$PWD/obj/heap_audit/stack_audit/check_failures
(cd "$work" && timeout 30 "$probe")
sh tools/stack_audit/run.sh > "$work/stack.csv"
sh tools/stack_audit/check.sh "$work/stack.csv"
sh tools/heap_audit/matrix.sh workers > "$work/workers.csv"
sh tools/heap_audit/check_workers.sh "$work/workers.csv"
sh tools/heap_audit/run.sh 4096 sweep > "$work/heap.csv"
echo "Stack, worker and heap checks passed"
