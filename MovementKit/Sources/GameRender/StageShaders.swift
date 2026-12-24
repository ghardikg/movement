/// Compiled when the app starts, so building needs no separate Metal toolchain.
let stageShaders = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float2 screen;     // pixels
    float2 origin;     // of the picture, pixels
    float2 center;     // of the eye, camera space
    float scale;       // pixels per camera unit
    float aspect;
    float distance;
    float mirrored;
    float dim, blur, brightness, time;
    float hasMask, hasImage, fullRange, isRGB;
    float4 edge;
    float4x4 color;
};

// The same projection as Eye and ScreenMap in Swift. A test compares the two.
static float4 place(float3 p, constant Uniforms& u) {
    float w = max(u.distance + p.z, u.distance * 0.12) / u.distance;
    float2 c = u.center + (p.xy - u.center) / w;
    float2 px = u.origin + u.scale * float2(u.mirrored > 0.5 ? c.x : u.aspect - c.x, c.y);
    float2 ndc = float2(px.x / u.screen.x * 2 - 1, 1 - px.y / u.screen.y * 2);
    return float4(ndc * w, 0.5 * w, w);
}
// Where a pixel sits in the unmirrored camera picture.
static float2 picture(float2 px, constant Uniforms& u) {
    float2 c = (px - u.origin) / u.scale;
    float x = u.mirrored > 0.5 ? c.x : u.aspect - c.x;
    return float2(1 - x / u.aspect, c.y);
}

struct Lit { float4 color [[color(0)]]; float4 glow [[color(1)]]; };
struct Flat { float4 position [[position]]; float2 uv; };

vertex Flat fullScreen(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    return { float4(p * 2 - 1, 0, 1), float2(p.x, 1 - p.y) };
}

static float3 rgb(float2 uv, texture2d<float> y, texture2d<float> c, constant Uniforms& u) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    if (u.isRGB > 0.5) return y.sample(s, uv).rgb;
    float3 v = float3(y.sample(s, uv).r, c.sample(s, uv).rg);
    v = u.fullRange > 0.5 ? v - float3(0, 0.5, 0.5) : (v - float3(16, 128, 128) / 255) * float3(255.0 / 219, 255.0 / 224, 255.0 / 224);
    return saturate((u.color * float4(v, 1)).rgb);
}

fragment Lit cameraPicture(Flat in [[stage_in]], constant Uniforms& u [[buffer(0)]], texture2d<float> y [[texture(0)]], texture2d<float> c [[texture(1)]]) {
    float2 uv = picture(in.position.xy, u);
    float3 col = float3(0.018, 0.02, 0.032);
    if (all(uv >= 0) && all(uv <= 1) && u.hasImage > 0.5) {
        if (u.blur > 0.01) {
            col = 0;
            for (int i = -2; i <= 2; i++) for (int j = -2; j <= 2; j++) col += rgb(uv + float2(i, j) * u.blur * 0.006, y, c, u) / 25;
        } else col = rgb(uv, y, c, u);
        // Dimming also takes out a little colour, so the bright things stand out without hiding the player.
        float g = dot(col, float3(0.2126, 0.7152, 0.0722));
        col = mix(col, float3(g), u.dim * 0.45) * (1 - u.dim * 0.85);
        float2 q = in.position.xy / u.screen - 0.5;
        col *= 1 - 0.35 * smoothstep(0.35, 0.8, length(q));
    }
    return { float4(col, 1), float4(0) };
}

struct MarkIn { float4 p[4]; float4 color; float4 more; };   // more: kind, glow, a, b
struct MarkOut { float4 position [[position]]; float2 uv; float depth; float4 color [[flat]]; float4 more [[flat]]; };

vertex MarkOut markVertex(uint v [[vertex_id]], uint i [[instance_id]], constant MarkIn* marks [[buffer(1)]], constant Uniforms& u [[buffer(0)]]) {
    constant MarkIn& m = marks[i];
    MarkOut o;
    o.position = place(m.p[v].xyz, u);
    o.uv = float2(v & 1 ? 1 : -1, v & 2 ? 1 : -1);
    o.depth = m.p[v].z; o.color = m.color; o.more = m.more;
    return o;
}

static float boxDistance(float2 p, float2 half_, float r) {
    float2 q = abs(p) - half_ + r;
    return length(max(q, 0)) + min(max(q.x, q.y), 0.0) - r;
}

static float behind(float depth, float2 px, texture2d<float> mask, constant Uniforms& u) {
    if (u.hasMask < 0.5 || depth <= 0.02) return 1;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return 1 - smoothstep(0.35, 0.75, mask.sample(s, picture(px, u)).r) * smoothstep(0.02, 0.15, depth);
}

fragment Lit markFragment(MarkOut in [[stage_in]], constant Uniforms& u [[buffer(0)]], texture2d<float> mask [[texture(2)]]) {
    float2 p = in.uv;
    int kind = int(in.more.x + 0.5);
    float a = in.more.z, b = in.more.w, r = length(p), w = fwidth(r) * 1.2, alpha = 0, white = 0, hot = 0;
    float3 col = in.color.rgb;
    if (kind == 0) { alpha = 1 - smoothstep(1 - w, 1, r); }
    else if (kind == 1) { alpha = smoothstep(1 - a - w, 1 - a, r) * (1 - smoothstep(1 - w, 1, r)); hot = 1; }
    else if (kind == 2) { alpha = pow(saturate(1 - r), 2.2); }
    else if (kind == 3) {
        // A glass ball with a bright core, a rim and a highlight.
        alpha = 1 - smoothstep(1 - w, 1, r);
        float z = sqrt(saturate(1 - r * r)), rim = pow(1 - z, 1.6);
        float swirl = 0.5 + 0.5 * sin(6 * p.x + 4 * p.y * z + u.time * 3);
        col = mix(col * (0.45 + 0.25 * swirl), col * 1.25, rim) + col * pow(z, 6) * 0.55;
        white = 0.9 * exp(-14 * length_squared(p - float2(-0.36, -0.42))) + 0.35 * rim;
        hot = 0.4 + rim; alpha *= 0.94;
    }
    else if (kind == 4) { float2 q = float2(max(abs(p.x) * a - (a - 1), 0.0), p.y); float d = length(q), e = fwidth(d) * 1.2; alpha = 1 - smoothstep(1 - e, 1, d); white = 0.4 * saturate(1 - d * 1.8); hot = 0.5; }
    else if (kind == 5) {
        float line = floor(b / 10) / 1000, corner = b - floor(b / 10) * 10;
        float d = boxDistance(p * float2(a, 1), float2(a, 1), min(corner, 1.0)), e = fwidth(d);
        alpha = smoothstep(-line - e, -line, d) * (1 - smoothstep(-e, 0, d)); hot = 1;
    }
    else if (kind == 6) { float d = boxDistance(p * float2(a, 1), float2(a, 1), min(b, 1.0)), e = fwidth(d); alpha = 1 - smoothstep(-e, 0, d); }
    else if (kind == 7) { alpha = pow(saturate(1 - max(length(p), 0.0)), 0.8); }
    else if (kind == 8) {
        // An arrow head pointing along +x.
        float d = abs(p.y) * 0.9 + p.x; float t = smoothstep(0.02, 0.10, d) * (1 - smoothstep(0.50, 0.58, d)) * step(abs(p.y), 0.92);
        alpha = t; hot = 1;
    }
    else {
        // Floor lines that run toward the player. a: cells across, b: how far they have moved.
        float2 g = float2((p.x * 0.5 + 0.5) * a, (p.y * 0.5 + 0.5) * a * 0.9 - b), f = abs(fract(g) - 0.5), e = fwidth(g);
        float l = max(1 - smoothstep(0.0, 1.6 * e.x + 0.012, 0.5 - f.x), 1 - smoothstep(0.0, 1.6 * e.y + 0.02, 0.5 - f.y));
        alpha = l * smoothstep(-1.0, -0.2, p.y) * (1 - smoothstep(0.7, 1.0, abs(p.x))) * (1 - 0.6 * smoothstep(0.7, 1.0, p.y)); hot = 0.4;
    }
    alpha *= in.color.a * behind(kind == 9 || kind == 7 ? 0.2 : in.depth, in.position.xy, mask, u);
    float k = kind == 7 ? 1 : u.brightness;
    col = (col + white) * k;
    Lit o;
    o.color = float4(col * alpha, alpha * (kind == 2 ? 0.15 : 1));
    o.glow = float4(col * alpha * in.more.y * (0.5 + hot), alpha * (kind == 7 || kind == 6 ? 0.6 : 0.0));
    return o;
}

struct BoxIn { float4 center; float4 half_; float4 color; float4 edge; float4 more; };   // center.w: angle, half.w: corner, more: glow, phase, warning
struct BoxOut { float4 position [[position]]; float2 p; float2 size [[flat]]; float depth; uint face [[flat]]; uint id [[flat]]; };

vertex BoxOut boxVertex(uint v [[vertex_id]], uint i [[instance_id]], constant BoxIn* boxes [[buffer(1)]], constant Uniforms& u [[buffer(0)]]) {
    constant BoxIn& b = boxes[i];
    // Back first, then the sides, then the front, so the see-through faces stack in the right order.
    uint face = v / 6, k = v % 6;
    float2 q = float2((k == 1 || k == 3 || k == 4) ? 1 : -1, (k == 2 || k == 4 || k == 5) ? 1 : -1);
    if (k == 3) q = float2(1, -1);
    float3 h = b.half_.xyz, l; float2 size;
    if (face == 0) { l = float3(q * h.xy, h.z); size = h.xy; }
    else if (face == 5) { l = float3(q * h.xy, -h.z); size = h.xy; }
    else if (face == 1) { l = float3(-h.x, q.y * h.y, q.x * h.z); size = h.zy; }
    else if (face == 2) { l = float3(h.x, q.y * h.y, q.x * h.z); size = h.zy; }
    else if (face == 3) { l = float3(q.x * h.x, -h.y, q.y * h.z); size = h.xz; }
    else { l = float3(q.x * h.x, h.y, q.y * h.z); size = h.xz; }
    float s = sin(b.center.w), c = cos(b.center.w);
    float3 w = float3(l.x * c - l.y * s, l.x * s + l.y * c, l.z) + b.center.xyz;
    BoxOut o;
    o.position = place(w, u); o.p = q * size; o.size = size; o.depth = w.z; o.face = face; o.id = i;
    return o;
}

fragment Lit boxFragment(BoxOut in [[stage_in]], constant BoxIn* boxes [[buffer(1)]], constant Uniforms& u [[buffer(0)]], texture2d<float> mask [[texture(2)]]) {
    constant BoxIn& b = boxes[in.id];
    bool flat_ = in.face == 0 || in.face == 5;
    float corner = flat_ ? b.half_.w : 0.0;
    float d = boxDistance(in.p, in.size, corner), e = fwidth(d);
    float inside = 1 - smoothstep(-e, 0, d);
    // A bright bevel along every edge, and a softer band inside it.
    float width = max(0.0045, 1.4 * e), line = smoothstep(-width - e, -width, d), band = smoothstep(-0.05, 0.0, d);
    float2 g = in.p * 22 + float2(0, b.more.y);
    float weave = 0.5 + 0.5 * sin(g.x + g.y) ;
    float sheen = pow(0.5 + 0.5 * sin(in.p.x * 9 + in.p.y * 6 - u.time * 1.6 + b.more.y), 10);
    float2 st = fract((in.p.x + in.p.y) * 9 - u.time * 0.6) ;
    float stripes = b.more.z > 0.5 ? smoothstep(0.45, 0.5, st.x) * 0.35 : 0;
    float face = in.face == 5 ? 1 : in.face == 0 ? 0.3 : 0.55;
    float3 body = b.color.rgb * (0.30 + 0.12 * weave + stripes) + b.edge.rgb * band * 0.42 + sheen * 0.16;
    float a = saturate((0.30 + 0.05 * weave + 0.25 * band + 0.1 * sheen + stripes * 0.35) * face);
    float3 col = mix(body, b.edge.rgb * 0.75 + 0.35, line);
    a = mix(a, in.face == 0 ? 0.35 : 0.96, line) * inside * b.color.a * behind(in.depth, in.position.xy, mask, u);
    col *= u.brightness;
    Lit o;
    o.color = float4(col * a, a);
    o.glow = float4(b.edge.rgb * u.brightness * a * (line * 1.3 + band * 0.25) * b.more.x * face, a * 0.25);
    return o;
}

// Glow: shrink, blur in two directions, add back.
fragment float4 shrink(Flat in [[stage_in]], texture2d<float> t [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 d = 1.0 / float2(t.get_width(), t.get_height());
    return (t.sample(s, in.uv + d * float2(-1, -1)) + t.sample(s, in.uv + d * float2(1, -1)) + t.sample(s, in.uv + d * float2(-1, 1)) + t.sample(s, in.uv + d)) / 4;
}
fragment float4 blurPass(Flat in [[stage_in]], texture2d<float> t [[texture(0)]], constant float2& dir [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 d = dir / float2(t.get_width(), t.get_height());
    float4 c = t.sample(s, in.uv) * 0.227;
    c += (t.sample(s, in.uv + d * 1.385) + t.sample(s, in.uv - d * 1.385)) * 0.316;
    c += (t.sample(s, in.uv + d * 3.231) + t.sample(s, in.uv - d * 3.231)) * 0.0703;
    return c;
}
fragment float4 finish(Flat in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float> near_ [[texture(1)]], texture2d<float> far_ [[texture(2)]], constant Uniforms& u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 c = scene.sample(s, in.uv).rgb;
    float3 g = near_.sample(s, in.uv).rgb * 0.75 + far_.sample(s, in.uv).rgb * 0.95;
    c = 1 - (1 - saturate(c)) * exp(-g);
    float2 q = abs(in.uv - 0.5) * 2;
    float rim = pow(max(q.x, q.y), 7.0);
    c = mix(c, u.edge.rgb, saturate(u.edge.a * rim));
    return float4(c, 1);
}
"""
