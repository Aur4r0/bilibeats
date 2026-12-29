#version 460 core

#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uResolution;
uniform float uTime;
uniform vec4 uColor0;
uniform vec4 uColor1;
uniform vec4 uColor2;
uniform vec4 uColor3;

layout(location = 0) out vec4 fragColor;

float hash12(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

void main() {
  vec2 safeRes = max(uResolution, vec2(1.0));
  vec2 uv = FlutterFragCoord().xy / safeRes;

  // Aspect-correct centered coordinates so glow lobes stay circular on widescreen windows.
  float aspect = safeRes.x / safeRes.y;
  vec2 p = (uv - 0.5) * vec2(aspect, 1.0);

  // Integer harmonics over uTime in [0, 2*pi) give an endless seamless loop with zero jump.
  float t = uTime;
  vec2 c0 = vec2(
    0.34 * sin(t + 0.2) + 0.08 * cos(2.0 * t),
    0.26 * cos(t - 0.4)
  ) * vec2(aspect * 0.72, 1.0);

  vec2 c1 = vec2(
    -0.36 * cos(t + 1.1) + 0.10 * sin(2.0 * t + 0.6),
    0.28 * sin(t + 0.9)
  ) * vec2(aspect * 0.72, 1.0);

  vec2 c2 = vec2(
    0.24 * sin(2.0 * t - 0.7) - 0.16 * cos(t),
    -0.30 * cos(t + 2.1) + 0.08 * sin(2.0 * t)
  ) * vec2(aspect * 0.72, 1.0);

  vec2 c3 = vec2(
    -0.22 * sin(t + 2.4) + 0.12 * cos(2.0 * t + 1.3),
    -0.20 * sin(2.0 * t - 0.9) - 0.12 * cos(t + 0.5)
  ) * vec2(aspect * 0.72, 1.0);

  // Smooth exponential falloff lobes blended with normalized weights (cheap for iGPUs).
  float w0 = exp(-2.3 * dot(p - c0, p - c0)) + 0.04;
  float w1 = exp(-2.1 * dot(p - c1, p - c1)) + 0.04;
  float w2 = exp(-2.5 * dot(p - c2, p - c2)) + 0.04;
  float w3 = exp(-2.0 * dot(p - c3, p - c3)) + 0.04;

  float wSum = w0 + w1 + w2 + w3;
  vec3 color = (uColor0.rgb * w0 + uColor1.rgb * w1 + uColor2.rgb * w2 + uColor3.rgb * w3) / wSum;

  // Subtle ambient lift in the center and gentle dark vignette toward window edges.
  float edge = smoothstep(0.15, 1.25, length(uv - 0.5) * 1.45);
  color *= mix(1.06, 0.62, edge);

  // Soft 1-LSB dither to prevent 8-bit banding on dark gradients.
  float dither = (hash12(FlutterFragCoord().xy) - 0.5) / 255.0;
  color = clamp(color + dither, 0.0, 1.0);

  fragColor = vec4(color, 1.0);
}
