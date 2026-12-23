#pragma once
#include <cmath>
#include <cstdint>
#include <cstring>
#include <cstdlib>
#include <cctype>
using byte=unsigned char;
inline uint32_t millis(){return 400;}
inline double radians(double d){return d*M_PI/180;}
inline double degrees(double r){return r*180/M_PI;}
inline double sq(double x){return x*x;}
#define TWO_PI (2*M_PI)
