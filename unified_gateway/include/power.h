#pragma once
namespace Unified {
constexpr int commandPower(int requested,int reported,bool upgraded){
  return requested>10 && reported<=10 && !upgraded ? 10 : requested;
}
constexpr int MaxPower=22;
constexpr bool validPower(int dbm) { return dbm>=0 && dbm<=MaxPower; }
constexpr int restoredPower(int dbm) { return validPower(dbm) ? dbm : MaxPower; }
}
