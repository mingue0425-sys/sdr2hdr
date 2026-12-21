// Minimal C++ stand-in for the Metal types the deblock draft uses, so the draft can be type-checked and run on a CPU.
#include <cstdint>
#include <cmath>
#include <algorithm>
typedef unsigned int uint;
#define kernel
#define constant const
#define device
#define thread_position_in_grid
template <typename T> struct v2 {
  T x, y;
  v2() : x(0), y(0) {}
  v2(T a) : x(a), y(a) {}
  v2(T a, T b) : x(a), y(b) {}
  template <typename U> explicit v2(v2<U> o) : x(T(o.x)), y(T(o.y)) {}
};
#define OP(o) \
  template <typename T> v2<T> operator o(v2<T> a, v2<T> b) { return v2<T>(a.x o b.x, a.y o b.y); } \
  template <typename T, typename S> v2<T> operator o(v2<T> a, S b) { return v2<T>(a.x o T(b), a.y o T(b)); }
OP(+) OP(-) OP(*) OP(/)
typedef v2<float> float2; typedef v2<int> int2; typedef v2<uint> uint2;
struct uint4 { uint x, y, z, w; };
struct float4 { float x, y, z, w; float r;
  float4() : x(0), y(0), z(0), w(0), r(0) {}
  explicit float4(float a) : x(a), y(a), z(a), w(a), r(a) {}
  float4(float a, float b, float c, float d) : x(a), y(b), z(c), w(d), r(a) {} };
template <typename T> v2<T> min(v2<T> a, v2<T> b) { return v2<T>(std::min(a.x, b.x), std::min(a.y, b.y)); }
template <typename T> v2<T> clamp(v2<T> v, v2<T> lo, v2<T> hi) { return v2<T>(std::clamp(v.x, lo.x, hi.x), std::clamp(v.y, lo.y, hi.y)); }
inline float min(float a, float b) { return std::min(a, b); }
inline float max(float a, float b) { return std::max(a, b); }
inline float clamp(float v, float a, float b) { return std::clamp(v, a, b); }
inline float mix(float a, float b, float t) { return a + (b - a) * t; }
inline float rint(float a) { return std::rint(a); }
inline float abs(float a) { return std::fabs(a); }
inline float2 floor(float2 a) { return float2(std::floor(a.x), std::floor(a.y)); }
namespace access { struct read {}; struct write {}; struct read_write {}; }
#include <vector>
#include <memory>
#include <cassert>
struct Storage { uint w, h; std::vector<float4> px; };
template <typename T, typename A> struct texture2d {
  std::shared_ptr<Storage> s;
  float4 read(uint2 p) const { assert(p.x < s->w && p.y < s->h); return s->px[p.y * s->w + p.x]; }
  void write(float4 v, uint2 p) const { assert(p.x < s->w && p.y < s->h); s->px[p.y * s->w + p.x] = v; }
  uint get_width() const { return s->w; }
  uint get_height() const { return s->h; }
};
struct SDRToHDRParameters { float yOffset, yScale, sdrDequantizeStrength, sdrDeblockStrength; int sdrDeblockMaxLevel; float sdrDeblockRangeCodes, sdrDeblockClampCodes; int sdrDeblockGate; float sdrDeblockGrainGuard; };
