#!/bin/bash
check_rust_fixture() {
    local project="$PROJECT_DIR/$1/rust"
    case "$OSTYPE" in msys*|cygwin*) ;; *) return 0 ;; esac
    if ! command -v cargo >/dev/null; then skip "Rust $2" "нет Cargo"; return; fi
    if cargo test --locked --manifest-path "$project/Cargo.toml" "$2" -- --exact; then pass "Rust $2"
    else fail "Rust $2" "паритет" "отличие"; fi
}
