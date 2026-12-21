#!/usr/bin/env bash
set -euo pipefail

shared_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd -- "$shared_dir/../.." && pwd)"

example_dir="${1:-$repo_root/wasm-project/triangle}"
if [[ "$example_dir" != /* ]]; then
    example_dir="$repo_root/$example_dir"
fi
example_dir="$(cd -- "$example_dir" && pwd)"

source_dir="$example_dir/target/out/web/debug"
if [[ ! -d "$source_dir" ]]; then
    printf 'No build output found at %s\n' "$source_dir" >&2
    printf 'Build the example first, e.g. %s/build.sh\n' "$example_dir" >&2
    exit 1
fi

files=(
    loader.mjs
    engine.mjs
    aot_host.mjs
    wasi_host.mjs
    wasm_imports.mjs
    canvas_input.mjs
    audio_host.mjs
    websocket_host.mjs
)

for file in "${files[@]}"; do
    if [[ ! -f "$source_dir/$file" ]]; then
        printf 'Missing generated host file: %s\n' "$source_dir/$file" >&2
        exit 1
    fi
done

for file in "${files[@]}"; do
    cp "$source_dir/$file" "$shared_dir/$file"
done

printf 'Synced %d shared host files from %s\n' "${#files[@]}" "$source_dir"
