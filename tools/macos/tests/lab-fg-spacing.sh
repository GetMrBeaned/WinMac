#!/bin/bash
# Exercise the delay calculation used by the present path without starting Wine.
set -eu
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
    printf '%s\n' '#include <math.h>' '#include <assert.h>'
    sed -n '/^static double fg_real_delay(/,/^}/p' tools/macos/metal-bridge.sh
    cat <<'C'
int main(void) {
    for (int us = 0; us <= 250000; us++) {
        double dt = us * 1e-6;
        assert(fg_real_delay(dt, 0) == fmin(0.014, fmax(0.004, dt * 0.35)));
        double t = fg_real_delay(dt, 1);
        assert(t >= 0.004 && t <= 0.024);
        if (us) assert(t >= fg_real_delay((us - 1) * 1e-6, 1));
    }
    assert(ceil(120 * fg_real_delay(1.0 / 60, 1)) == 1);
    assert(ceil(120 * fg_real_delay(1.0 / 30, 1)) == 2);
    assert(ceil(120 * fg_real_delay(1.0 / 22, 1)) == 3);
    assert(ceil(120 * fg_real_delay(1.0 / 18, 1)) == 3);
    assert(fg_real_delay(0.125, 1) == 0.024);
}
C
} > "$tmp/check.c"
cc -Wall -Werror "$tmp/check.c" -o "$tmp/check"
"$tmp/check"
