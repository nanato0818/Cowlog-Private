#pragma once
#include <cstddef>
#include <cstdint>
namespace Unified {
enum class Route { Drop, Water, Collar };
// RadioLib supplies the exact length, including embedded NUL bytes on binary frames.
// Water nodes serialize one JSON object without a newline or a terminator.
inline Route route(const uint8_t *p, size_t n) {
  if (!p || !n || n>255) return Route::Drop;
  switch (*p) {
    case 0xd1: return n==32 ? Route::Collar : Route::Drop;
    case 0xd3: return n==36 ? Route::Collar : Route::Drop;
    case 0xd5: return n==40 ? Route::Collar : Route::Drop;
    case 0xd6: case 0xd8: case 0xd9: case 0xda: return n==44 || n==57 ? Route::Collar : Route::Drop;
    case '{': break;
    default: return Route::Drop;
  }
  if (n>240 || p[n-1]!='}') return Route::Drop;
  int depth=0;
  bool quoted=false,escaped=false;
  for (size_t i=0;i<n;i++) {
    uint8_t c=p[i];
    if (c<32) return Route::Drop;
    if (escaped) {escaped=false; continue;}
    if (quoted && c=='\\') {escaped=true; continue;}
    if (c=='"') quoted=!quoted;
    if (quoted) continue;
    if (c=='{') ++depth;
    if (c=='}' && --depth==0 && i+1!=n) return Route::Drop;
  }
  return !quoted && !depth ? Route::Water : Route::Drop;
}
}
