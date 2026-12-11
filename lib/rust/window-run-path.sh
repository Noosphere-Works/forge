# shellcheck shell=bash
# The dev shell's window run path: cargo links the directories of the
# libraries a window opens by name into every binary it builds for
# @cargoTarget@ (DT_RUNPATH), so those binaries find them without
# LD_LIBRARY_PATH, and the host programs they start keep the host's.
windowRunPathFlags() {
    local flags=CARGO_TARGET_@cargoTarget@_RUSTFLAGS
    local current=${!flags-}
    export "$flags"="${current:+$current }-C link-arg=-Wl,-rpath,@runPath@"
}
windowRunPathFlags
