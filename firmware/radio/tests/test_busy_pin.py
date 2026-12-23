"""Exercise the production TX launch with normal, stuck and wrapping BUSY inputs."""
from pathlib import Path
import subprocess
import tempfile

with tempfile.TemporaryDirectory() as temp:
    path=Path(temp)
    (path/'RadioLib.h').write_text("""
#include <cstdint>
uint32_t now, ticks, releaseAfter;
uint32_t millis(){return now;}
void delay(int n){ticks+=n;now+=n;}
enum {RADIOLIB_RADIO_MODE_NONE, RADIOLIB_RADIO_MODE_TX, RADIOLIB_SX126X_TX_TIMEOUT_NONE=0,
      RADIOLIB_ERR_NONE=0, RADIOLIB_ERR_SPI_CMD_TIMEOUT=-7};
struct Hal {bool digitalRead(int){return ticks<releaseAfter;}};
struct Module {Hal* hal;int getGpio(){return 3;} void setRfSwitchState(int){}};
struct SX1262 {
 Module* mod;int stagedMode=1,txMode=0,txResult=0;
 SX1262(Module* m):mod(m){} Module* getMod(){return mod;}
 int setTx(int){return txResult;} virtual int16_t launchMode(){return 27;}
};
""")
    (path/'test.cpp').write_text("""
#include "bounded_radio.h"
#include <cassert>
int main(){
 Hal hal;Module m{&hal}; CowlogRadio radio(&m);
 releaseAfter=7;assert(radio.launchMode()==0 && ticks==7 && radio.stagedMode==0);
 assert(radio.launchMode()==27);
 radio.stagedMode=1;ticks=0;now=UINT32_MAX-4;releaseAfter=2000;
 assert(radio.launchMode()==RADIOLIB_ERR_SPI_CMD_TIMEOUT && ticks==100);
 radio.stagedMode=1;radio.txResult=-3;assert(radio.launchMode()==-3);
}
""")
    subprocess.run(['c++','-std=c++17','-I',temp,'-I',str(Path(__file__).resolve().parents[1]),
                    str(path/'test.cpp'),'-o',str(path/'check')],check=True)
    subprocess.run([str(path/'check')],check=True)
    print('TX launch BUSY-pin tests passed')
