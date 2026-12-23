#pragma once
#include <stdint.h>
#include <cstring>

// TinyGPS++ can commit an earlier HDOP value on a blank GGA field.
// Pair position and dilution from one checksum-verified GGA only.
struct FixQuality {
  char header[6]{};
  uint16_t present=0;
  uint8_t field=0, offset=0;
  bool collecting=false, valid=false;
  bool malformed=false, decimalPoint=false, checksum=false;
  uint32_t at=0;
  int32_t lat=0, lon=0;
  uint16_t hdop100=0;
  uint8_t satellites=0;

  bool feed(char c, bool checksumOk) {
    if(c=='$'){
      collecting=true;field=offset=0;present=0;header[0]=0;
      malformed=decimalPoint=checksum=false;
      return false;
    }
    if(!collecting) return false;
    if(c=='\r' || c=='\n'){
      collecting=false;
      if(!checksumOk || !checksum || field<1) return false;
      // Only a complete, checksum-verified GGA can supersede a snapshot.
      // A no-fix or incomplete GGA must not inherit previous quality.
      valid=false;
      return !malformed && (present&0x1fe)==0x1fe;
    }
    if(checksum) return false;
    if(c=='*'){checksum=true;return false;}
    if(c==','){
      // Match TinyGPSPlus talkers before interpreting ANY field as GGA.
      // In RMC, for instance, field 6 contains E/W, not fix quality.
      if(field==0 && (offset!=5 || header[0]!='G' || !strchr("PNABL",header[1]) ||
                      strcmp(header+2,"GGA")!=0)) {
        collecting=false;
        return false;
      }
      if(field<15) ++field;
      offset=0;
      return false;
    }
    if(field==0 && offset<5){ header[offset]=c; header[offset+1]=0; }
    const bool digit=c>='0' && c<='9';
    if(field==6 && (offset || c<'1' || c>'5')) malformed=true;
    if(field==7 && (!digit || offset>=3)) malformed=true;
    if(field==8){
      if(c=='.' && !decimalPoint) decimalPoint=true;
      else if(!digit) malformed=true;
      if(offset>=8) malformed=true;
    }
    present|=uint16_t(1u<<field);
    if(offset<255) ++offset;
    return false;
  }

  void capture(uint32_t now,int32_t y,int32_t x,uint32_t count,uint32_t h){
    valid=count>=4 && count<=200 && h>0 && h<9900 && (x || y) &&
      y>=-90000000 && y<=90000000 && x>=-180000000 && x<=180000000;
    if(valid){at=now;lat=y;lon=x;satellites=count;hdop100=h;}
  }
  bool fresh(uint32_t now) const { return valid && now-at<=1500; }
};
