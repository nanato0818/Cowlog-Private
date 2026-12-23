#include "water_switch.h"
#include <cassert>
int main(){
 using namespace WaterSwitch;
 assert(!activeAt(0));
 apply(true,1,100);assert(!activeAt(101));
 registered=true;assert(!activeAt(102));
 apply(false,2,105);apply(true,1,107);assert(!activeAt(108));
 apply(true,3,109);assert(activeAt(110));
 assert(!activeAt(109+lifetimeUs));
 apply(true,3,110+lifetimeUs);assert(activeAt(111+lifetimeUs));
 apply(false,4,112+lifetimeUs);assert(!activeAt(113+lifetimeUs));
}
