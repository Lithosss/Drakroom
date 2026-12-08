#version 460 core

#include <flutter/runtime_effect.glsl>

// Poster swipe: "focus pull" between two adjacent photos.
//
// Blur is a spatial field rather than a whole-image amount: a light global
// defocus (uBlurA / uBlurB, driven by progress, speed and overscroll) plus a
// depth-of-field peak centred on the moving seam. The cross-fade band sits
// entirely inside that peak, so no sharp pixel is ever half-transparent, and
// the two photos are mixed in linear light so their colours bleed into each
// other instead of averaging to grey. No third colour is introduced.
//
// Every curve and constant lives in poster_page.dart; this file only applies
// them per pixel. Uniform order must match _PosterSwipeShaderPainter.

// Viewport & texture dimensions (logical px / texture px)
uniform vec2 uSize;
uniform vec2 uImgASize;
uniform vec2 uImgBSize;

// Swipe kinematics
uniform float uFrac;
uniform float uBlurA;     // global defocus of the outgoing photo, logical px
uniform float uBlurB;     // global defocus of the incoming photo, logical px
uniform float uSeamBlur;  // depth-of-field peak at the seam, already × envelope
uniform float uScaleA;
uniform float uScaleB;
uniform float uOffsetA;
uniform float uOffsetB;

// Seam geometry
uniform float uSeamCenter;
uniform float uFeather;   // width of the cross-fade band
uniform float uBand;      // 1/e half-width of the blur peak
uniform float uWobble;    // max horizontal bend of the boundary, already × envelope
uniform float uGlow;      // envelope for saturation hold + halation

// Blur pyramids: (tile width, tile height, available 0/1)
uniform vec3 uPyrA;
uniform vec3 uPyrB;

// Logical heights of the static graduated frost at the title and the tail.
uniform float uStill;
uniform vec2 uFrost;

uniform sampler2D uTexA;
uniform sampler2D uTexB;
uniform sampler2D uPyrTexA;
uniform sampler2D uPyrTexB;

out vec4 fragColor;

const float PI = 3.14159265359;
const float GOLDEN_ANGLE = 2.39996322973;
const float MAX_LEVEL_SIGMA = 34.0;

// Mirrors kPosterPyramidSigmas in poster_blur_pyramid.dart.
float levelSigma(int i) {
  if (i == 0) return 2.0;
  if (i == 1) return 4.0;
  if (i == 2) return 8.0;
  if (i == 3) return 14.0;
  if (i == 4) return 22.0;
  return 34.0;
}

float quintic(float t) {
  t = clamp(t, 0.0, 1.0);
  return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}

vec3 toLinear(vec3 c) { return pow(max(c, vec3(0.0)), vec3(2.2)); }
vec3 toSrgb(vec3 c) { return pow(max(c, vec3(0.0)), vec3(1.0 / 2.2)); }

// Interleaved gradient noise: dithers soft gradients and jitters the fallback.
float ign(vec2 p) {
  return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

// Maps viewport coordinates to BoxFit.cover texture UVs with parallax & zoom.
vec2 coverUv(vec2 screenPos, vec2 viewSize, vec2 texSize, float scale, float offsetX) {
  vec2 p = (screenPos - vec2(offsetX, 0.0) - viewSize * 0.5) / max(scale, 0.001) + viewSize * 0.5;
  float viewAspect = viewSize.x / max(viewSize.y, 1.0);
  float texAspect = texSize.x / max(texSize.y, 1.0);
  vec2 uv = p / max(viewSize, vec2(1.0));
  if (texAspect > viewAspect) {
    uv.x = (uv.x - 0.5) * (viewAspect / texAspect) + 0.5;
  } else {
    uv.y = (uv.y - 0.5) * (texAspect / viewAspect) + 0.5;
  }
  return clamp(uv, vec2(0.001), vec2(0.999));
}

// Logical-pixel blur radius → aspect-correct UV step (fallback disk blur).
vec2 coverUvStep(vec2 viewSize, vec2 texSize, float scale) {
  float viewAspect = viewSize.x / max(viewSize.y, 1.0);
  float texAspect = texSize.x / max(texSize.y, 1.0);
  vec2 stepUv = vec2(1.0) / max(viewSize * scale, vec2(1.0));
  if (texAspect > viewAspect) {
    stepUv.x *= (viewAspect / texAspect);
  } else {
    stepUv.y *= (texAspect / viewAspect);
  }
  return stepUv;
}

// Pyramid tile texels per logical pixel for a cover-fitted image.
float tileTexelsPerPx(vec2 viewSize, vec2 texSize, vec3 pyr, float scale) {
  float viewAspect = viewSize.x / max(viewSize.y, 1.0);
  float texAspect = texSize.x / max(texSize.y, 1.0);
  if (texAspect > viewAspect) return pyr.y / max(viewSize.y * scale, 1.0);
  return pyr.x / max(viewSize.x * scale, 1.0);
}

// Atlas: 3 columns × 2 rows, level i at column i % 3, row i / 3.
vec2 atlasUv(vec2 uv, vec3 pyr, int level) {
  vec2 halfTexel = vec2(0.5) / max(pyr.xy, vec2(1.0));
  vec2 inTile = clamp(uv, halfTexel, vec2(1.0) - halfTexel);
  float col = float(level - (level / 3) * 3);
  float row = float(level / 3);
  return vec2((col + inTile.x) / 3.0, (row + inTile.y) / 2.0);
}

// SkSL forbids sampler2D parameters, so each image gets its own copy.
vec3 sampleA(vec2 uv, float sigmaPx, float jitter) {
  vec3 sharp = texture(uTexA, uv).rgb;
  if (sigmaPx <= 0.05) return sharp;
  if (uPyrA.z > 0.5) {
    float s = min(sigmaPx * tileTexelsPerPx(uSize, uImgASize, uPyrA, uScaleA), MAX_LEVEL_SIGMA);
    if (s < 2.0) return mix(sharp, texture(uPyrTexA, atlasUv(uv, uPyrA, 0)).rgb, s / 2.0);
    int lo = 0;
    for (int i = 1; i < 6; i++) {
      if (s >= levelSigma(i)) lo = i;
    }
    if (lo >= 5) return texture(uPyrTexA, atlasUv(uv, uPyrA, 5)).rgb;
    float t = (s - levelSigma(lo)) / (levelSigma(lo + 1) - levelSigma(lo));
    return mix(texture(uPyrTexA, atlasUv(uv, uPyrA, lo)).rgb,
               texture(uPyrTexA, atlasUv(uv, uPyrA, lo + 1)).rgb, clamp(t, 0.0, 1.0));
  }
  // Pyramid not built yet: 13-tap golden-angle disk.
  vec2 stepUv = coverUvStep(uSize, uImgASize, uScaleA);
  float spread = sigmaPx * 1.85;
  vec3 acc = sharp * 0.16;
  float totalW = 0.16;
  for (int i = 0; i < 12; i++) {
    float fi = float(i) + 0.5;
    float r = sqrt(fi / 12.0);
    float a = fi * GOLDEN_ANGLE + jitter;
    vec2 suv = clamp(uv + vec2(cos(a), sin(a)) * (r * spread) * stepUv, vec2(0.001), vec2(0.999));
    float w = exp(-2.2 * r * r);
    acc += texture(uTexA, suv).rgb * w;
    totalW += w;
  }
  return acc / totalW;
}

vec3 sampleB(vec2 uv, float sigmaPx, float jitter) {
  vec3 sharp = texture(uTexB, uv).rgb;
  if (sigmaPx <= 0.05) return sharp;
  if (uPyrB.z > 0.5) {
    float s = min(sigmaPx * tileTexelsPerPx(uSize, uImgBSize, uPyrB, uScaleB), MAX_LEVEL_SIGMA);
    if (s < 2.0) return mix(sharp, texture(uPyrTexB, atlasUv(uv, uPyrB, 0)).rgb, s / 2.0);
    int lo = 0;
    for (int i = 1; i < 6; i++) {
      if (s >= levelSigma(i)) lo = i;
    }
    if (lo >= 5) return texture(uPyrTexB, atlasUv(uv, uPyrB, 5)).rgb;
    float t = (s - levelSigma(lo)) / (levelSigma(lo + 1) - levelSigma(lo));
    return mix(texture(uPyrTexB, atlasUv(uv, uPyrB, lo)).rgb,
               texture(uPyrTexB, atlasUv(uv, uPyrB, lo + 1)).rgb, clamp(t, 0.0, 1.0));
  }
  vec2 stepUv = coverUvStep(uSize, uImgBSize, uScaleB);
  float spread = sigmaPx * 1.85;
  vec3 acc = sharp * 0.16;
  float totalW = 0.16;
  for (int i = 0; i < 12; i++) {
    float fi = float(i) + 0.5;
    float r = sqrt(fi / 12.0);
    float a = fi * GOLDEN_ANGLE + jitter;
    vec2 suv = clamp(uv + vec2(cos(a), sin(a)) * (r * spread) * stepUv, vec2(0.001), vec2(0.999));
    float w = exp(-2.2 * r * r);
    acc += texture(uTexB, suv).rgb * w;
    totalW += w;
  }
  return acc / totalW;
}

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 viewSize = max(uSize, vec2(1.0));

  // Read the blur from the photo's own pyramid rather than filtering the
  // framebuffer. Only the two frosted bands need extra texture samples.
  float top = 1.0 - clamp(fragCoord.y / max(uFrost.x, 1.0), 0.0, 1.0);
  float tail = 1.0 - clamp((viewSize.y - fragCoord.y) / max(uFrost.y, 1.0), 0.0, 1.0);
  float frost = max(46.0 * pow(top, 1.15), 22.0 * pow(tail, 1.3));
  if (uStill > 0.5) {
    vec2 uv = coverUv(fragCoord, viewSize, uImgASize, 1.0, 0.0);
    fragColor = vec4(sampleA(uv, frost, 0.0), 1.0);
    return;
  }

  // A low-frequency bend so the eye can't lock onto a straight moving line.
  float yN = fragCoord.y / viewSize.y;
  float wob = uWobble * (0.7 * sin(yN * 5.2 + uFrac * 2.4 + 0.7) +
                         0.3 * sin(yN * 11.7 - uFrac * 3.1 + 2.1));
  float x = fragCoord.x - wob;

  float mask = quintic((x - (uSeamCenter - uFeather * 0.5)) / max(uFeather, 1.0));
  float q = (x - uSeamCenter) / max(uBand, 1.0);
  float prox = exp(-q * q);
  float seamBlur = uSeamBlur * prox;

  float jitter = ign(fragCoord) * (2.0 * PI);

  vec3 colA = vec3(0.0);
  if (mask < 0.999) {
    vec2 uvA = coverUv(fragCoord, viewSize, uImgASize, uScaleA, uOffsetA);
    float blurA = uBlurA + seamBlur;
    if (uPyrA.z > 0.5) blurA = max(blurA, frost);
    colA = toLinear(sampleA(uvA, blurA, jitter));
  }
  vec3 colB = vec3(0.0);
  if (mask > 0.001) {
    vec2 uvB = coverUv(fragCoord, viewSize, uImgBSize, uScaleB, uOffsetB);
    float blurB = uBlurB + seamBlur;
    if (uPyrB.z > 0.5) blurB = max(blurB, frost);
    colB = toLinear(sampleB(uvB, blurB, jitter + 1.5707963));
  }

  // Linear-light mix: colours bleed into each other, no muddy midpoint.
  vec3 col = mix(colA, colB, mask);

  // Light through ground glass: hold the saturation blur takes away, lift a
  // little highlight. Only on the seam, only mid-swipe.
  float h = prox * uGlow;
  float luma = dot(col, vec3(0.2126, 0.7152, 0.0722));
  col = mix(vec3(luma), col, 1.0 + 0.18 * h);
  col += col * 0.12 * h;

  col = toSrgb(col) + (ign(fragCoord + 17.0) - 0.5) / 255.0;
  fragColor = vec4(col, 1.0);
}
