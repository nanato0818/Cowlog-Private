#pragma once
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <ArduinoJson.h>
#include <Preferences.h>
#include <esp_ota_ops.h>
#include "image_guard.h"
#include <mbedtls/pk.h>
#include <mbedtls/sha256.h>
#include "ota_local.h"
#include "parent/include/aws_ca.h"

#ifndef COWLOG_BUILD
#define COWLOG_BUILD 5
#endif
#define OTA_STR1(x) #x
#define OTA_STR(x) OTA_STR1(x)
extern "C" bool verifyRollbackLater() { return true; }

namespace CowlogOta {
static const char marker[] = "COWLOG-IMAGE:" OTA_ROLE ":" OTA_STR(COWLOG_BUILD) ":END";
static void confirm(bool healthy) {
  Serial.println(marker);
  esp_ota_img_states_t state;
  if (esp_ota_get_state_partition(esp_ota_get_running_partition(), &state) != ESP_OK ||
      state != ESP_OTA_IMG_PENDING_VERIFY) return;
  Preferences prefs;
  healthy = healthy && prefs.begin("ota_health", false);
  prefs.end();
  if (healthy) esp_ota_mark_app_valid_cancel_rollback();
  else esp_ota_mark_app_invalid_rollback_and_reboot();
}

static bool decode(const char *src, uint8_t *dst, size_t size) {
  if (!src || strlen(src) != size * 2) return false;
  for (size_t i = 0; i < size; ++i) {
    char pair[] = {src[i*2], src[i*2+1], 0};
    if (strspn(pair,"0123456789abcdef") != 2) return false;
    dst[i] = strtoul(pair,nullptr,16);
  }
  return true;
}

// The offline signer binds the target role, monotonic build, byte length and image digest.
static bool verify(uint32_t version, size_t size, const char *hash, const char *sig) {
  if (!sig || strlen(sig)>156 || strlen(sig)%2) return false;
  uint8_t signature[78], digest[32];
  if (!decode(sig, signature, strlen(sig)/2)) return false;
  String manifest = String(OTA_ROLE)+"\n"+version+"\n"+uint32_t(size)+"\n"+hash+"\n";
  mbedtls_sha256_ret((const uint8_t*)manifest.c_str(),manifest.length(),digest,0);
  mbedtls_pk_context key;
  mbedtls_pk_init(&key);
  bool ok = mbedtls_pk_parse_public_key(&key,(const uint8_t*)OTA_PUBLIC_KEY,sizeof(OTA_PUBLIC_KEY))==0 &&
    mbedtls_pk_verify(&key,MBEDTLS_MD_SHA256,digest,32,signature,strlen(sig)/2)==0;
  mbedtls_pk_free(&key);
  return ok;
}

static bool stage() {
  char id[32];
  snprintf(id,sizeof(id),"%s-%012llX",OTA_ROLE,(unsigned long long)ESP.getEfuseMac());
  WiFiClientSecure tls;
  tls.setCACert(CLOUD_CA);
  tls.setHandshakeTimeout(8);
  HTTPClient http;
  http.setReuse(false);
  http.setTimeout(6000); http.setConnectTimeout(6000);
  if (!http.begin(tls,String(OTA_API)+"/v1/ota/"+id+"/check/"+uint32_t(COWLOG_BUILD))) return false;
  http.addHeader("Authorization",String("Bearer ")+OTA_TOKEN);
  if (http.GET()!=200) return false;
  JsonDocument doc;
  if (deserializeJson(doc,http.getString())) return false;
  http.end();
  tls.stop();
  const uint32_t version=doc["version"] | 0u, size=doc["size"] | 0u;
  const char *url=doc["url"] | "", *hash=doc["sha256"] | "";
  const esp_partition_t *part=esp_ota_get_next_update_partition(nullptr);
  uint8_t expected[32];
  if (version<=COWLOG_BUILD || !part || !size || size>part->size || strncmp(url,"https://",8) ||
      !decode(hash,expected,32) || !verify(version,size,hash,doc["signature"] | "")) return false;
  Preferences attempts;
  if (!attempts.begin("unified_ota",false) || attempts.getUInt("attempted",0)==version) return false;
  // New HTTPClient: never forward device credentials to S3.
  WiFiClientSecure download;
  download.setCACert(CLOUD_CA); download.setHandshakeTimeout(8);
  HTTPClient file;
  file.setTimeout(6000); file.setConnectTimeout(6000);
  if (!file.begin(download,url) || file.GET()!=200 || file.getSize()!=int(size)) return false;
  esp_ota_handle_t handle;
  if (esp_ota_begin(part,size,&handle)!=ESP_OK) return false;
  mbedtls_sha256_context sha;
  mbedtls_sha256_init(&sha); mbedtls_sha256_starts_ret(&sha,0);
  uint8_t buffer[1024], digest[32];
  Unified::ImageGuard target;
  uint32_t written=0, last=millis(), start=last;
  auto *stream=file.getStreamPtr();
  while (written<size && millis()-last<8000 && millis()-start<180000) {
    int available=stream->available();
    if (available<=0) { if (!file.connected()) break; delay(5); continue; }
    size_t want=std::min(size_t(size-written),std::min(sizeof(buffer),size_t(available)));
    int n=stream->read(buffer,want);
    if (n<=0 || esp_ota_write(handle,buffer,n)!=ESP_OK) break;
    target.add(buffer,n);
    mbedtls_sha256_update_ret(&sha,buffer,n); written+=n; last=millis();
  }
  mbedtls_sha256_finish_ret(&sha,digest); mbedtls_sha256_free(&sha);
  if (!target.found() || written!=size || memcmp(expected,digest,32)) { esp_ota_abort(handle); return false; }
  if (esp_ota_end(handle)!=ESP_OK || attempts.putUInt("attempted",version)!=sizeof(version)) return false;
  if (esp_ota_set_boot_partition(part)==ESP_OK) return true;
  attempts.remove("attempted");
  return false;
}
}
