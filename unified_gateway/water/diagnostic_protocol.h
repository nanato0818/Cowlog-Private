#pragma once
#include "water_protocol.h"
namespace Water {
inline bool validSensorDiagnostic(JsonVariantConst p){
 if(!p.is<JsonObjectConst>() || !p["v"].is<unsigned>() || p["v"]!=VERSION || p["t"]!="diag" || !p["n"].is<unsigned>() || !sensorCount(p["n"].as<unsigned>()) || !p["b"].is<uint32_t>() || !p["q"].is<uint32_t>() || !p["q"].as<uint32_t>())return false;
 auto a=p["z"].as<JsonArrayConst>();if(a.size()!=10 || !a[0].is<unsigned>() || !tankFor(p["n"],a[0]) || !a[1].is<unsigned>() || a[1].as<unsigned>()>5)return false;
 if((a[2].isNull())!=(a[3].isNull()))return false;
 if(!a[2].isNull()&&(!a[2].is<unsigned>()||a[2].as<unsigned>()>65535))return false;
 for(unsigned i=3;i<6;++i)if(!a[i].isNull()&&!a[i].is<uint32_t>())return false;
 for(unsigned i=6;i<10;++i)if(!a[i].is<uint32_t>())return false;
 auto c=p["c"].as<JsonArrayConst>();if(c.size()!=3)return false;for(auto v:c)if(!v.is<uint32_t>())return false;
 return true;
}
inline const char* diagnosticState(unsigned s){switch(s){case 0:return "valid";case 1:return "below_range";case 2:return "above_range";case 3:return "no_bytes";case 4:return "no_good_frame";default:return "insufficient_samples";}}
}
