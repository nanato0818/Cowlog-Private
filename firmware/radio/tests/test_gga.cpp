// Compile against the same TinyGPSPlus as the collar.
#include "../child/src/fix_quality.h"
#include "../child/src/gps_window.h"
#include <TinyGPS++.h>
#include <cassert>
#include <cstdio>
#include <string>
static TinyGPSPlus gps;
static FixQuality q;
static void feed(std::string line,bool corrupt=false) {
  unsigned sum=0;
  for(char c:line) sum^=uint8_t(c);
  char suffix[8];
  std::snprintf(suffix,sizeof suffix,"*%02X\r\n",sum^unsigned(corrupt));
  for(char c:"$"+line+suffix){
    if(q.feed(c,gps.encode(c)) && gps.location.isValid() && gps.hdop.isValid() &&
        gps.hdop.age()<100 && gps.satellites.isValid() && gps.satellites.age()<100){
      q.capture(millis(),lround(gps.location.lat()*1e6),lround(gps.location.lng()*1e6),
                gps.satellites.value(),gps.hdop.value());
    }
  }
}
int main(){
  std::string prefix="GNGGA,120000,3500.000,N,13900.000,E,";
  std::string suffix=",10.0,M,5.0,M,,";
  feed(prefix+"1,09,1.25"+suffix,true);assert(!q.valid);
  feed(prefix+"1,09,1.25"+suffix);
  assert(q.fresh(millis()) && q.hdop100==125 && q.satellites==9 &&
         q.lat==35000000 && q.lon==139000000);
  // RMC field 6 is E/W, not GGA fix quality. Deliberately change
  // coordinates to catch pairing a newer RMC with the old GGA's HDOP.
  feed("GNRMC,120001,A,3600.000,N,14000.000,E,0,0,211226,,,A");
  assert(gps.location.lat()==36 && gps.location.lng()==140);
  assert(q.valid && q.lat==35000000 && q.lon==139000000 && q.hdop100==125);
  feed("GPGSA,A,3,01,02,03,04,05,06,07,08,,,,,1.9,1.1,1.6");
  feed("GPGSV,1,1,01,08,42,156,38");
  feed("GNVTG,0,T,,M,0,N,0,K,A");
  feed("GPGGAextra,120000,3500.000,N,13900.000,E,0,00,0.99"+suffix);
  feed("GNGGA,120002,3600.000,N,14000.000,E,1,11,0.70"+suffix,true);
  assert(q.valid && q.hdop100==125 && q.satellites==9 && q.lat==35000000);
  assert(q.fresh(millis()+1500));
  assert(!q.fresh(millis()+1501));
  feed(prefix+"1,09,"+suffix);assert(!q.valid);
  feed(prefix+"1,03,1.0"+suffix);assert(!q.valid);
  feed(prefix+"1,09,99.99"+suffix);assert(!q.valid);
  feed(prefix+"1,09,0.80"+suffix);assert(q.valid && q.hdop100==80);
  feed(prefix+"0,00,0.99"+suffix);assert(!q.valid);
  for (const char *bad : {"1,09,1.xx","1,09,1.2.3","1,09,","1,,1.2",
                          "1,0x,1.2","10,09,1.2","6,09,1.2","1,09,0.00"}) {
    feed(prefix+"1,09,1.25"+suffix);assert(q.valid);
    feed(prefix+bad+suffix);assert(!q.valid);
  }
  feed("GPGGA,120003,3600.000,S,14000.000,W,2,06,9.60"+suffix);
  assert(q.valid && q.lat==-36000000 && q.lon==-140000000 &&
         q.hdop100==960 && q.satellites==6);
  feed("GNGGA,120004,,,,,0,00,99.99,,,,,,");assert(!q.valid);
  feed(prefix+"1,04,2.00"+suffix);assert(q.valid && q.hdop100==200);
  q.at=UINT32_MAX-100;
  assert(q.fresh(1399) && !q.fresh(1400));
  // Replay a cold fix with coordinates first, high dilution, then good GGA.
  GpsWindow::QualityWait wait;
  for (uint32_t second=0;second<=8;++second) {
    feed(prefix+(second<4 ? "1,06," : second<8 ? "1,06,9.6" : "1,06,1.4")+suffix);
    feed("GNRMC,120000,A,3500.000,N,13900.000,E,0,0,211226,,,A");
    assert(wait.done(second*1000,0,4.03f,q.fresh(millis()),millis()-q.at,
                     q.hdop100)==(second==8));
  }
}
