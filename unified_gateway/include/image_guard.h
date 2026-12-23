#pragma once
#include <stddef.h>
#include <stdint.h>
#include <cstring>
namespace Unified {
// Match the exact integrated target and partition scheme, including across OTA chunks.
class ImageGuard {
  static constexpr char target[]="UNIFIED-S3:WATER-COW:V1";
  size_t matched=0;
 public:
  bool found() const{return matched==sizeof(target)-1;}
  void add(const uint8_t* data,size_t len){
    for(size_t i=0;i<len && !found();++i){
      if(data[i]==target[matched])++matched;
      else matched=data[i]==target[0]?1:0;
    }
  }
};
}
