import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
const source=await readFile(new URL('../analysis.js',import.meta.url));
const {summarize}=await import('data:text/javascript;base64,'+source.toString('base64'));
const point=(minutes,offset,extra={})=>({measured_at:new Date(minutes*60000).toISOString(),stream_id:1,
 latitude:35+offset,longitude:139,gps_accuracy_m:10,hdop:2,satellites:8,interval_seconds:60,...extra});
const report=rows=>summarize(rows,0,1,7300000,7300000)[0];
const still=report(Array.from({length:121},(_,i)=>point(i,i%2*.000054)));
assert.equal(still.meters,0);
assert.equal(still.tracked,7200);
const walk=report(Array.from({length:13},(_,i)=>point(i,i*.000054)).reverse());
assert.ok(Math.abs(walk.meters-72.0543)<.01);
for(const b of [point(5,.0009),point(1,.0009,{stream_id:2}),point(0,.0009),point(1,.003),
 point(1,.0009,{hdop:6}),point(1,.0009,{satellites:3})]){
 assert.equal(report([point(0,0),b]).tracked,0);
}
const slow=report([point(0,0,{interval_seconds:300}),point(5,.0009,{interval_seconds:300})]);
assert.ok(Math.abs(slow.meters-100.0754)<.01);
console.log('PASS route drift, slow walk, gap, reboot, time, spike, GPS quality, interval');
const {maintenance,trackRows}=await import('data:text/javascript;base64,'+source.toString('base64'));
for(const change of [{gps_accuracy_m:null},{gps_accuracy_m:26},{track_usable:false}]){
  const bad=report([point(0,0),point(1,.0002,change),point(2,.0004)]);
  assert.equal(bad.fixes,2);
  assert.equal(bad.meters,0);
  assert.equal(bad.tracked,0);
}
const reflected=[point(0,0),point(1,.00032),point(2,-.00006),point(2.5,.00027)];
assert.deepEqual(trackRows(reflected).map(r=>r.track_usable!==false),[true,false,false,true]);
assert.equal(report(reflected).meters,0);
assert.equal(report([point(0,0),point(1,.00117),point(2,.00007)]).meters,0);
assert.equal(report([point(0,0),point(2,.0007)]).tracked,0);
assert.equal(report([point(0,0),point(1,.0003),point(1,.0004)]).fixes,1);
assert.ok(report([point(0,0),point(1,.0003),point(2,.0006)]).meters>66);
assert.equal(maintenance(reflected,'1970-01-01',3600000,7200000).validFixes,2);
console.log('PASS missing precision, spikes, missing intervals, duplicate times, maintenance report');
