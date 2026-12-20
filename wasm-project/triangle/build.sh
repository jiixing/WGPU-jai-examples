#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$project_dir"

jacket build --target web

output_dir="$project_dir/target/out/web/debug"
cp index.html "$output_dir/index.html"

printf 'Built WebAssembly site: %s\n' "$output_dir"
printf 'Serve it with: python3 -m http.server -d "%s"\n' "$output_dir"
