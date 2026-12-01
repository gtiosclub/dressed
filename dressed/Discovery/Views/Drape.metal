#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Cloth distortion for `ClosetRail`. The top edge is pinned like a shoulder on a hanger, so
// movement grows toward the hem. `amount` is 0 at rest and 1 mid swipe; `phase` moves the folds.
[[ stitchable ]] float2 drape(float2 position, float2 size, float amount, float phase) {
    float2 uv = position / max(size, float2(1.0));
    float hang = smoothstep(0.0, 1.0, uv.y);

    // Vertical pleats that travel across the card.
    float folds = sin(uv.x * 17.0 + uv.y * 3.0 + phase) * 7.0
                + sin(uv.x * 31.0 - uv.y * 5.0 + phase * 1.7) * 2.5;
    // The hem trails behind the swipe.
    float trail = hang * hang * 26.0;
    float ripple = sin(uv.x * 12.0 + phase) * 9.0;

    // A distortion shader returns where to sample from, so a negative x pushes pixels right.
    float2 offset = float2(folds * (0.25 + hang) - trail, ripple * hang);
    return position + offset * amount;
}
