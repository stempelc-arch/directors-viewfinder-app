//
//  Waveform.metal
//  DirectorsViewfinder
//
//  GPU waveform engine. Two passes:
//
//   1. accumulate — every input pixel atomically increments the (column,
//      value-bin) cell of a counter buffer, one set of bins per channel (R,G,B
//      and luma). This is the scatter that a CPU loop can't do cheaply; on the
//      GPU it's thousands of threads hitting atomics in parallel.
//
//   2. resolve — reads the counter buffer, normalises each cell against the peak
//      count, applies a brightness curve, and writes a tinted RGBA waveform
//      texture (luma OR overlaid-RGB depending on `mode`).
//
//  Layout of the counter buffer: 4 planes (R,G,B,Luma), each `cols * bins`
//  uint cells. Plane p, column x, bin b  →  index  p*cols*bins + b*cols + x.
//

#include <metal_stdlib>
using namespace metal;

struct WaveParams {
    uint cols;      // waveform columns
    uint bins;      // value bins (vertical resolution)
    uint srcW;      // input width
    uint srcH;      // input height
    uint mode;      // 0 = luma, 1 = overlaid RGB
};

// Plane indices.
constant uint PLANE_R = 0;
constant uint PLANE_G = 1;
constant uint PLANE_B = 2;
constant uint PLANE_L = 3;

inline uint cellIndex(uint plane, uint x, uint b, uint cols, uint bins) {
    return plane * cols * bins + b * cols + x;
}

// MARK: - Pass 1: accumulate
//
// One thread per input pixel. Reads the source texture, maps the pixel to its
// waveform column and each channel to its value bin, and atomically bumps the
// counter cells.

kernel void waveform_accumulate(
    texture2d<float, access::read> src      [[texture(0)]],
    device atomic_uint*            counts   [[buffer(0)]],
    constant WaveParams&           p        [[buffer(1)]],
    uint2                          gid      [[thread_position_in_grid]])
{
    if (gid.x >= p.srcW || gid.y >= p.srcH) { return; }

    float4 c = src.read(gid);

    uint col = min(p.cols - 1, (uint)((float)gid.x * (float)p.cols / (float)p.srcW));
    float binScale = (float)(p.bins - 1);

    uint rb = min(p.bins - 1, (uint)(c.r * binScale + 0.5));
    uint gb = min(p.bins - 1, (uint)(c.g * binScale + 0.5));
    uint bb = min(p.bins - 1, (uint)(c.b * binScale + 0.5));
    float luma = clamp(0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b, 0.0, 1.0);
    uint lb = min(p.bins - 1, (uint)(luma * binScale + 0.5));

    atomic_fetch_add_explicit(&counts[cellIndex(PLANE_R, col, rb, p.cols, p.bins)], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&counts[cellIndex(PLANE_G, col, gb, p.cols, p.bins)], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&counts[cellIndex(PLANE_B, col, bb, p.cols, p.bins)], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&counts[cellIndex(PLANE_L, col, lb, p.cols, p.bins)], 1u, memory_order_relaxed);
}

// MARK: - Pass 2: resolve to texture
//
// One thread per OUTPUT pixel (cols × bins). Row 0 of the output is the TOP of
// the trace (high code value), so we flip the bin. Brightness scales with the
// cell's share of the per-column max (a soft normalisation that keeps dense
// pile-ups bright and sparse hits faint — the Resolve look).

inline float traceCurve(float d) {
    // d in 0..1 → brightness. Gentle gamma; sparse stays dim, dense blooms.
    return clamp(pow(d, 0.65) * 1.4, 0.0, 1.0);
}

// Reads a cell with a small separable blur (vertical-weighted) so the trace
// reads as smooth threads instead of hard texels. Samples ±RADIUS bins and ±1
// column with a triangular weighting.
constant int VR = 3;   // vertical blur radius (bins)

inline float blurredCell(const device uint* counts, uint plane,
                         uint x, int b, uint cols, uint bins, float inv) {
    float sum = 0.0;
    float wsum = 0.0;
    for (int dx = -1; dx <= 1; ++dx) {
        int xx = clamp((int)x + dx, 0, (int)cols - 1);
        float wx = (dx == 0) ? 1.0 : 0.5;
        for (int db = -VR; db <= VR; ++db) {
            int bb = b + db;
            if (bb < 0 || bb >= (int)bins) continue;
            float wb = 1.0 - (float)abs(db) / (float)(VR + 1);  // triangular
            float w = wx * wb;
            sum += (float)counts[cellIndex(plane, (uint)xx, (uint)bb, cols, bins)] * w;
            wsum += w;
        }
    }
    return wsum > 0.0 ? (sum / wsum) * inv : 0.0;
}

kernel void waveform_resolve(
    texture2d<float, access::write> out      [[texture(0)]],
    const device uint*              counts   [[buffer(0)]],
    constant WaveParams&            p        [[buffer(1)]],
    constant float&                 peak     [[buffer(2)]],
    uint2                           gid      [[thread_position_in_grid]])
{
    if (gid.x >= p.cols || gid.y >= p.bins) { return; }

    uint x = gid.x;
    int b = (int)(p.bins - 1 - gid.y);      // flip: top row = high value
    float inv = peak > 0.0 ? 1.0 / peak : 0.0;

    float4 outc = float4(0.0, 0.0, 0.0, 0.0);

    if (p.mode == 0u) {
        float d = blurredCell(counts, PLANE_L, x, b, p.cols, p.bins, inv);
        float v = traceCurve(d);
        outc = float4(v, v, v, v);
    } else {
        float r  = traceCurve(blurredCell(counts, PLANE_R, x, b, p.cols, p.bins, inv));
        float g  = traceCurve(blurredCell(counts, PLANE_G, x, b, p.cols, p.bins, inv));
        float bl = traceCurve(blurredCell(counts, PLANE_B, x, b, p.cols, p.bins, inv));
        float3 col = float3(r, 0.0, 0.0) * float3(1.0, 0.18, 0.18)
                   + float3(0.0, g, 0.0) * float3(0.18, 1.0, 0.30)
                   + float3(0.0, 0.0, bl) * float3(0.30, 0.45, 1.0);
        col = min(col, float3(1.0));
        outc = float4(col, max(r, max(g, bl)));
    }

    out.write(outc, gid);
}

// MARK: - Peak reduction helper
//
// Finds the maximum cell count so the resolve pass can normalise. One thread per
// column does a serial max over its bins for the active plane(s); writes into a
// per-column max buffer that the CPU (or a tiny second reduction) finishes.
// Simpler + robust: per-column partial max, CPU takes the final max of `cols`.

kernel void waveform_colmax(
    const device uint*    counts  [[buffer(0)]],
    device uint*          colMax  [[buffer(1)]],
    constant WaveParams&  p       [[buffer(2)]],
    uint                  x       [[thread_position_in_grid]])
{
    if (x >= p.cols) { return; }
    uint m = 0u;
    // For luma mode use the luma plane; for RGB use the max across R,G,B.
    if (p.mode == 0u) {
        for (uint b = 0; b < p.bins; ++b) {
            m = max(m, counts[cellIndex(PLANE_L, x, b, p.cols, p.bins)]);
        }
    } else {
        for (uint b = 0; b < p.bins; ++b) {
            m = max(m, counts[cellIndex(PLANE_R, x, b, p.cols, p.bins)]);
            m = max(m, counts[cellIndex(PLANE_G, x, b, p.cols, p.bins)]);
            m = max(m, counts[cellIndex(PLANE_B, x, b, p.cols, p.bins)]);
        }
    }
    colMax[x] = m;
}
