#ifndef __PPFX_NTSC__
#define __PPFX_NTSC__

// =====================================================================================================================
// FlaxPostProcessingFx - NTSC composite signal emulation (single pass, no engine dependencies)
//
// Model: the picture is encoded to a composite signal sampled at 4x the colour subcarrier (4fsc, as in real digital
// NTSC decoders: 14.318 MHz, 768 active samples per line) and decoded again with FIR filters.
//
// Why 4fsc: the subcarrier advances exactly 90 degrees per signal sample, so cos/sin of the carrier are only ever
// 0 / +1 / -1. There is no sincos per tap: the carrier is rotated with a swizzle and a negation.
// Encode and decode are fused, so one texture fetch per tap covers all of it:
//   PPFX_NTSC_QUALITY 0:  9 fetches  (luma 5 taps, I + Q 9 taps)
//   PPFX_NTSC_QUALITY 1: 13 fetches  (luma 5 taps, I 9 taps, Q 13 taps -> narrower Q band, like real NTSC)
//
// Filters (all box-4 based, exact zeros at fsc and 2fsc, at 14.318 MHz):
//   luma   [1 2 2 2 1] / 8                 ~1.5 MHz -3 dB, notches the carrier -> dot crawl only at colour edges
//   chroma box5 (x) box5   (9 taps)        ~1.1 MHz -3 dB (I)
//   chroma box5 (x)3       (13 taps)       ~0.9 MHz -3 dB (Q, quality 1)
//
// Input must be display-referred (gamma encoded) colour, i.e. run this after tone mapping.
// Use a clamping linear sampler (bilinear acts as the analogue pre-filter when samples fall between texels).
// =====================================================================================================================

// Compile-time options: define before including to override
#ifndef PPFX_NTSC_QUALITY
#define PPFX_NTSC_QUALITY 1
#endif

// Carrier phase advance per scanline, in quarter cycles. NTSC: 227.5 cycles per line -> 180 degrees -> 2
#ifndef PPFX_NTSC_LINE_STEP
#define PPFX_NTSC_LINE_STEP 2
#endif

// Carrier phase advance per frame, in quarter cycles. 2 = moving dot crawl (NTSC), 0 = static pattern
#ifndef PPFX_NTSC_FRAME_STEP
#define PPFX_NTSC_FRAME_STEP 2
#endif

#if PPFX_NTSC_QUALITY >= 1
#define PPFX_NTSC_RADIUS 6
#else
#define PPFX_NTSC_RADIUS 4
#endif
#define PPFX_NTSC_TAPS (PPFX_NTSC_RADIUS * 2 + 1)

static const float3x3 PPFX_RGB2YIQ = float3x3(
    0.2989,  0.5870,  0.1140,
    0.5959, -0.2744, -0.3216,
    0.2115, -0.5229,  0.3114);

static const float3x3 PPFX_YIQ2RGB = float3x3(
    1.0,  0.9560,  0.6210,
    1.0, -0.2720, -0.6474,
    1.0, -1.1060,  1.7046);

// Kernel weights per tap (index 0 = leftmost). Zero entries are folded away by the compiler after unrolling.
// Chroma weights include the x2 demodulation gain.
#if PPFX_NTSC_QUALITY >= 1
static const float PPFX_NTSC_WY[PPFX_NTSC_TAPS] =
{
    0, 0, 0, 0, 0.125, 0.25, 0.25, 0.25, 0.125, 0, 0, 0, 0
};
static const float PPFX_NTSC_WI[PPFX_NTSC_TAPS] =
{
    0, 0, 0.25 / 8.0, 1.0 / 8.0, 2.0 / 8.0, 3.0 / 8.0, 3.5 / 8.0, 3.0 / 8.0, 2.0 / 8.0, 1.0 / 8.0, 0.25 / 8.0, 0, 0
};
static const float PPFX_NTSC_WQ[PPFX_NTSC_TAPS] =
{
    0.125 / 32.0, 0.75 / 32.0, 2.25 / 32.0, 4.75 / 32.0, 7.875 / 32.0, 10.5 / 32.0, 11.5 / 32.0,
    10.5 / 32.0, 7.875 / 32.0, 4.75 / 32.0, 2.25 / 32.0, 0.75 / 32.0, 0.125 / 32.0
};
#else
static const float PPFX_NTSC_WY[PPFX_NTSC_TAPS] =
{
    0, 0, 0.125, 0.25, 0.25, 0.25, 0.125, 0, 0
};
static const float PPFX_NTSC_WI[PPFX_NTSC_TAPS] =
{
    0.25 / 8.0, 1.0 / 8.0, 2.0 / 8.0, 3.0 / 8.0, 3.5 / 8.0, 3.0 / 8.0, 2.0 / 8.0, 1.0 / 8.0, 0.25 / 8.0
};
#define PPFX_NTSC_WQ PPFX_NTSC_WI
#endif

// Encodes and decodes one output pixel.
// tex:           scene colour (display-referred)
// samp:          linear clamp sampler
// uv:            screen UV
// activeSamples: signal samples per active line (768 = 4fsc NTSC). Lower = coarser chroma and wider artifacts
// lineCount:     scanlines used for the carrier phase pattern (e.g. 240)
// frame:         frame counter, or time * rate (e.g. Time * 60). Truncated to int internally, so no floor() needed.
//                Drives dot crawl through PPFX_NTSC_FRAME_STEP
// artifacting:   chroma leaking into luma (dot crawl, artifact colour stripes). 1 = physical, 0 = none
// fringing:      luma leaking into chroma (rainbow fringes on fine luma detail). 1 = physical, 0 = none
// saturation:    chroma gain after decoding
float3 PPFX_Ntsc(Texture2D tex, SamplerState samp, float2 uv, float activeSamples, float lineCount, float frame,
                 float artifacting, float fringing, float saturation)
{
    float invSamples = 1.0 / activeSamples;
    float n0 = floor(uv.x * activeSamples);
    float scanline = floor(uv.y * lineCount);

    // Carrier phase of the leftmost tap in quarter cycles (& 3 is a correct modulo for negative ints too)
    int p = ((int)n0 - PPFX_NTSC_RADIUS + (int)scanline * PPFX_NTSC_LINE_STEP + (int)frame * PPFX_NTSC_FRAME_STEP) & 3;
    float pf = (float)p;
    // (cos, sin) of p * 90 degrees: p = 0 -> (1, 0), 1 -> (0, 1), 2 -> (-1, 0), 3 -> (0, -1)
    float2 cs = (p & 1) ? float2(0.0, 2.0 - pf) : float2(1.0 - pf, 0.0);

    float x = (n0 + 0.5 - PPFX_NTSC_RADIUS) * invSamples;
    float y = 0.0;
    float2 iq = 0.0;

    [unroll]
    for (int k = 0; k < PPFX_NTSC_TAPS; k++)
    {
        float3 yiq = mul(PPFX_RGB2YIQ, tex.SampleLevel(samp, float2(x, uv.y), 0).rgb);

        // Modulated chroma: I cos + Q sin
        float c = dot(yiq.yz, cs);

        // Luma decoder sees Y + chroma crosstalk, chroma decoder sees chroma + luma crosstalk
        y += PPFX_NTSC_WY[k] * (yiq.x + artifacting * c);
        iq += float2(PPFX_NTSC_WI[k], PPFX_NTSC_WQ[k]) * ((fringing * yiq.x + c) * cs);

        // Next sample: carrier +90 degrees
        cs = float2(-cs.y, cs.x);
        x += invSamples;
    }

    return saturate(mul(PPFX_YIQ2RGB, float3(y, iq * saturation)));
}

// Custom Code node wrapper, packs the parameters into node inputs.
// in0: xy = screen UV, z = active samples per line (768), w = line count (240)
// in1: x = frame counter or Time * 60, y = artifacting (1), z = fringing (1), w = saturation (1)
// Example: Output0.xyz = PPFX_NtscNode(<scene colour texture>, SamplerLinearClamp, Input0, Input1);
float3 PPFX_NtscNode(Texture2D tex, SamplerState samp, float4 in0, float4 in1)
{
    return PPFX_Ntsc(tex, samp, in0.xy, in0.z, in0.w, in1.x, in1.y, in1.z, in1.w);
}

#endif