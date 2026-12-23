#pragma once
#include <cstdint>
#include <cstring>
namespace Water {
constexpr uint32_t PARENT_BUILD=2026121103;
constexpr char PARENT_VERSION[]="2.7.2";
constexpr char OTA_IMAGE_MARKER[]="MIZULOG_PARENT:2026121103:mizulog-parent-xiao-esp32s3-8mb-v1";
constexpr char OTA_MODEL[]="mizulog-parent-xiao-esp32s3-8mb-v1";
constexpr char OTA_ORIGIN[]="https://d2zawdpnxdsds2.cloudfront.net";
inline bool otaHash(const char* s){if(strlen(s)!=64)return false;for(unsigned i=0;i<64;++i)if(!((s[i]>='0'&&s[i]<='9')||(s[i]>='a'&&s[i]<='f')))return false;return true;}
inline bool otaPath(const char* url){
 constexpr char prefix[]="https://mizulog-parent-ota-511100781044-ap-northeast-1.s3.ap-northeast-1.amazonaws.com/firmware/parent/";
 if(strlen(url)>4096||strncmp(url,prefix,sizeof(prefix)-1))return false;
 const char* p=url+sizeof(prefix)-1;const char* query=strchr(p,'?');if(!query||query==p)return false;
 for(const char* c=p;c<query;++c)if(!((*c>='a'&&*c<='z')||(*c>='A'&&*c<='Z')||(*c>='0'&&*c<='9')||*c=='-'||*c=='_'||*c=='.'))return false;
 for(const char* c=query+1;*c;++c)if(!((*c>='a'&&*c<='z')||(*c>='A'&&*c<='Z')||(*c>='0'&&*c<='9')||strchr("-_.~%=&",*c)))return false;
 return !strstr(url,"..")&&strstr(query,"X-Amz-Signature=")&&strstr(query,"X-Amz-Credential=");
}
inline bool otaWindow(int64_t now,int64_t expires){return now>=1700000000&&expires>now&&expires-now<=7*86400;}
}
