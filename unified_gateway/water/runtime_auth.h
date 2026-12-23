#pragma once
#include <cstring>
#include <cstdio>
#ifdef ARDUINO
#include <mbedtls/md.h>
#else
#include <CommonCrypto/CommonHMAC.h>
#endif
inline void runtimeMac(const uint8_t *key,const char *body,char out[33]){
  unsigned char digest[32];
#ifdef ARDUINO
  mbedtls_md_hmac(mbedtls_md_info_from_type(MBEDTLS_MD_SHA256),key,32,(const unsigned char*)body,strlen(body),digest);
#else
  CCHmac(kCCHmacAlgSHA256,key,32,body,strlen(body),digest);
#endif
  for(unsigned i=0;i<16;++i)snprintf(out+i*2,3,"%02x",digest[i]);
}
inline bool runtimeVerified(const uint8_t *key,const char *body,const char *mac){char expected[33];runtimeMac(key,body,expected);unsigned diff=0;for(unsigned i=0;i<32;++i)diff|=expected[i]^mac[i];return diff==0;}
