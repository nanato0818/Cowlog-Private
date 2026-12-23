import struct,sys
from pathlib import Path
root=Path('.pio/build')
data=(root/'unified_s3/partitions.bin').read_bytes()
parts={}
end=0x9000
for i in range(0,len(data),32):
 magic,kind,sub,offset,size,name,flags=struct.unpack_from('<HBBII16sI',data,i)
 if magic!=0x50aa:break
 assert end==offset
 end=offset+size
 parts[name.rstrip(b'\0').decode()]=(kind,sub,offset,size)
assert end==0x800000
assert parts['water']==(1,130,0x490000,0x1e0000)
assert parts['spiffs']==(1,130,0x670000,0x180000)
assert parts['nvs']==(1,2,0x9000,0x5000)
assert parts['app0'][3]==parts['app1'][3]
gateway=(root/'unified_s3/firmware.bin').read_bytes()
assert len(gateway)<parts['app0'][3]
assert b'UNIFIED-S3:WATER-COW:V1' in gateway and b'COWLOG-IMAGE:gateway:13:END' in gateway
assert b'MIZULOG_PARENT:' not in gateway
if "--gateway-only" in sys.argv:
 print("PASS gateway partitions, image identity and OTA space")
 sys.exit(0)
one,two=[(root/f'water_child_{n}/firmware.bin').read_bytes() for n in (1,2)]
assert one!=two
for image in [one,two]:
 assert b'UNIFIED-S3:WATER-COW:V1' not in image and b'2.7.3' in image
print("PASS partitions, image identity and OTA space")
