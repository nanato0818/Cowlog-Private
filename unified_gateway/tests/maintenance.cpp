#include <initializer_list>
#include "maintenance.h"
#include <cassert>
int main(){
 for(bool reboot:{true,false}){
  Maintenance::Command c{2000,42,reboot};
  assert(c.allowed(42,0,2000));
  assert(c.allowed(42,1999,2119));
  assert(!c.allowed(42,0,2120));
  assert(!c.allowed(42,0,1999));
  assert(!c.allowed(43,0,2000));
  assert(!c.allowed(42,2000,2001));
  assert(!c.allowed(42,2001,2001));
 }
}
