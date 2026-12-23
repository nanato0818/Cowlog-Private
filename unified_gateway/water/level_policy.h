#pragma once
#include "water_model.h"
namespace Water {
enum class LevelKind { Unknown, Measured, EmptyClamped, FullClamped, EstimatedFull };
struct LevelResult { LevelKind kind=LevelKind::Unknown; float percent=0; bool known()const{return kind!=LevelKind::Unknown;} };
inline const char* levelName(LevelKind k){switch(k){case LevelKind::Measured:return "measured";case LevelKind::EmptyClamped:return "empty_clamped";case LevelKind::FullClamped:return "full_clamped";case LevelKind::EstimatedFull:return "estimated_full";default:return "unknown";}}
inline LevelResult convertBounded(const Calibration &c,float mm,unsigned minimumMm=30){
  if(!c.valid()||!std::isfinite(mm)||minimumMm<1||mm<minimumMm||mm>4500)return {};
  if(mm>c.points[c.count-1].mm)return {LevelKind::EmptyClamped,0};
  if(mm<c.points[0].mm)return {LevelKind::FullClamped,100};
  float p=0;return c.convert(mm,p)?LevelResult{LevelKind::Measured,p}:LevelResult{};
}
// A failure is evidence only when explicitly reported in a received sensor packet.
// No timer/heartbeat synthesizes measurements. Freeze this deadline on receipt;
// reconnecting, queue retries and duplicate packets must never refresh it.
inline uint32_t failureFullLifetime(uint32_t reportedPeriodSec){
  if(reportedPeriodSec<10 || reportedPeriodSec>86400)reportedPeriodSec=30;
  const uint32_t seconds=reportedPeriodSec*3+90;
  return seconds<180?180:seconds>7200?7200:seconds;
}
inline int64_t failureFullUntil(bool sensorValid,const Calibration &c,
                                int64_t receivedAt,uint32_t reportedPeriodSec){
  if(sensorValid || !c.valid() || receivedAt<MIN_EPOCH)return 0;
  return receivedAt+failureFullLifetime(reportedPeriodSec);
}
inline bool failureFullActive(int64_t receivedAt,int64_t until,int64_t now){
  return receivedAt>=MIN_EPOCH && now>=receivedAt && until>receivedAt &&
         until-receivedAt<=7200 && now<until;
}
}
