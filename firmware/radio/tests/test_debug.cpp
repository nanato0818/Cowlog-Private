#include <cassert>
#include "../debug_session.h"
int main() {
  CowlogDebug::Session s;
  assert(!s.active(0));
  s.command(1,901,1000);assert(!s.active(1000));
  s.command(1,900,1000);
  assert(s.safe(1001,3900,false));
  for(int i=0;i<450;i++)s.command(1,900,1000+2000*i);
  assert(s.active(900999)&&!s.active(901000));
  s.command(1,900,901002);assert(!s.active(901002));
  s.command(2,800,1000000);
  s.command(2,5,1005000);
  assert(!s.active(1010000));
  s.command(3,600,1020000);
  s.result(false);s.result(false);s.result(true);
  assert(s.active(1025000));s.result(false);s.result(false);s.result(false);
  assert(!s.active(1030000));
  s.command(4,600,1040000);assert(!s.safe(1040010,3550,false));
  s.command(5,600,1050000);assert(!s.safe(1050010,65535,false));
  s.command(6,600,1060000);assert(!s.safe(1060010,3900,true));
  s.command(7,600,1070000);s.stop();assert(!s.active(1070001));
}
