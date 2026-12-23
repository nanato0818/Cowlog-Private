// A completed week in JST keeps the last day's totals comparable to the other six.
const animals = [
  ['こむぎ','0199',[1,1.12,.97,1.05,.91,.65,.27]],
  ['すず','0201',[.85,.98,1.1,.92,1.15,1.08,1.22]],
  ['あずき','0204',[1.15,.96,.64,.52,.72,.95,1.12]],
  ['ひなた','0212',[1,.89,1.08,1.16,.95,1.12,1.03]],
];
const STEP=300000, DAY=86400000;
export function demoWeek(lastDay){
  const end=Date.parse(lastDay+'T00:00:00+09:00')+DAY;
  const byDevice=new Map(), cows=[];
  for(const [index,[name,number,factors]] of animals.entries()){
    const id='demo-'+number, rows=[], recent=[];
    let angle=index*1.7;
    for(let d=0;d<7;d++){
      let sum=0;
      for(let i=0;i<288;i++){
        const ts=end-(7-d)*DAY+(i+1)*STEP-1000;
        const hour=i/12, daylight=Math.max(0,Math.sin((hour-5)*Math.PI/14));
        const rhythm=.28+.24*daylight+.075*Math.sin(hour*1.4+index)+.045*Math.cos(i*.37+d);
        const slowdown=index===0 && d===6 && i>=264 ? .42 : 1;
        const active=Math.round(300*rhythm*factors[d]*slowdown);
        angle+=active*.003;
        const stamp=new Date(ts).toISOString();
        rows.push({device_id:id,stream_id:1,seq:rows.length+1,measured_at:stamp,received_at:new Date(ts+1000).toISOString(),ingested_at:new Date(ts+2000).toISOString(),
          latitude:33.49885+.00052*Math.sin(angle),longitude:132.67375+.00091*Math.cos(angle),
          interval_seconds:300,coverage_seconds:300,activity_seconds:active,gps_accuracy_m:4,
          lora_rssi_dbm:Math.round(-83-7*index-14*Math.sin(angle)-5*Math.cos(hour)),
          lora_snr_db:Number((5-index-5*Math.sin(angle)+Math.cos(hour)).toFixed(1)),
          satellites:10,hdop:.9,battery_percent:94-Math.floor((d+i/288)*(1.5+index*.4))-index});
        if(i>=264)sum+=active;
      }
      recent.push(sum/7200);
    }
    const ratio=recent.pop(), baseline=recent.sort((a,b)=>a-b)[3];
    const check=ratio<=.01 || (baseline-ratio>=.10 && ratio<baseline/2);
    const p=rows.at(-1);
    const reason=check?`直近2時間の活動率は${Math.round(100*ratio)}%。過去6日の同時間帯（${Math.round(100*baseline)}%）より低下しています。`:
      `直近2時間の活動率は${Math.round(100*ratio)}%。普段の同時間帯は${Math.round(100*baseline)}%です。`;
    cows.push({id,device_id:id,number,name,status:check?'check':'normal',reason,activity_ratio:ratio,
      activity_comparison:{ratio:baseline,days:6},latest_measured_at:p.measured_at,latest_position:p,
      last_seen_at:p.measured_at,battery_percent:p.battery_percent});
    byDevice.set(id,rows);
  }
  return {cows, history(id,date){
    const start=Date.parse(date+'T00:00:00+09:00');
    return (byDevice.get(id)||[]).filter(r=>{const t=Date.parse(r.measured_at);return t>=start && t<start+DAY;});
  }};
}
