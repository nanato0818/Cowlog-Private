export const DAY = 86400000;
export const dateAt = ts => new Date(ts + 9 * 3600000).toISOString().slice(0,10);
const clock = ts => new Date(ts + 9 * 3600000).toISOString().slice(11,16);
const pct = (n,d) => d ? (100*n/d).toFixed(1)+'%' : '—';
const meters = n => n>=1000 ? (n/1000).toFixed(2)+' km' : n.toFixed(1)+' m';
const duration = seconds => seconds>=60 ? (seconds/60).toFixed(1)+' 分' : seconds.toFixed(0)+' 秒';
export function usableRoutePoint(r){
  return Number.isFinite(r.latitude) && Number.isFinite(r.longitude) && Math.abs(r.latitude)<=90 && Math.abs(r.longitude)<=180 &&
    (r.latitude!==0 || r.longitude!==0) && r.track_usable!==false && Number.isFinite(r.gps_accuracy_m) && r.gps_accuracy_m>0 && r.gps_accuracy_m<=25 &&
    (r.satellites==null || r.satellites>=4) && (r.hdop==null || (r.hdop>0 && r.hdop<=5));
}
function distance(a,b){
  const rad=Math.PI/180;
  const h=Math.sin((b.latitude-a.latitude)*rad/2)**2+Math.cos(a.latitude*rad)*Math.cos(b.latitude*rad)*Math.sin((b.longitude-a.longitude)*rad/2)**2;
  return 12742000*Math.asin(Math.sqrt(Math.min(h,1)));
}
// Mirror the route and uncertainty policy in the mobile route_segments.dart.
export function routeLinked(a,b){
  const gap=(Date.parse(b.measured_at)-Date.parse(a.measured_at))/1000;
  const period=b.interval_seconds>0?b.interval_seconds:300;
  const limit=Math.max(period*1.25,Math.min(150,1.5*period));
  return a.stream_id===b.stream_id && gap>0 && gap<=limit && distance(a,b)<=Math.max(18,gap*2.5);
}
// Preserve each rejected record as a gap, including on older/offline data.
export function trackRows(records,now=Infinity){
  const rows=records.filter(r=>Date.parse(r.measured_at)<=now)
    .sort((a,b)=>Date.parse(a.measured_at)-Date.parse(b.measured_at));
  const times=rows.map(r=>Date.parse(r.measured_at));
  const valid=rows.map((r,i)=>usableRoutePoint(r) && times[i]!==times[i-1] && times[i]!==times[i+1]);
  return rows.map((r,i)=>{
    const a=rows[i-1], b=rows[i+1];
    const spike=valid[i-1] && valid[i] && valid[i+1] && times[i+1]-times[i-1]<=150000 &&
      a.stream_id===r.stream_id && r.stream_id===b.stream_id &&
      distance(a,r)>=30 && distance(r,b)>=30 && distance(a,b)<=12;
    return valid[i] && !spike ? r : {...r,track_usable:false};
  });
}
export function summarize(records,start,count,step,now=Date.now()){
  const end=Math.min(now,start+step*count);
  const bins=Array.from({length:count},(_,i)=>({ts:start+i*step,active:0,covered:0,meters:0,tracked:0,fixes:0}));
  function spread(a,b,add){
    a=Math.max(a,start);b=Math.min(b,end);
    while(a<b){
      const i=Math.floor((a-start)/step), next=Math.min(b,start+(i+1)*step);
      add(bins[i],(next-a)/1000);a=next;
    }
  }
  const events=[];
  let previous=null, anchor=null;
  for(const row of trackRows(records,now)){
    const t=Date.parse(row.measured_at), interval=row.interval_seconds;
    if(!Number.isFinite(t)||t>now)continue;
    if(interval>0 && Number.isFinite(row.activity_seconds) && Number.isFinite(row.coverage_seconds) &&
        row.activity_seconds>=0 && row.activity_seconds<=row.coverage_seconds && row.coverage_seconds<=interval){
      events.push({t:t-interval*1000,row,open:true},{t,row,open:false});
    }
    if(!usableRoutePoint(row)){previous=null;anchor=null;continue;}
    if(t>=start && t<end)bins[Math.floor((t-start)/step)].fixes++;
    if(previous && routeLinked(previous.row,row)){
      const radius=Math.max(10,(anchor.gps_accuracy_m??8)+(row.gps_accuracy_m??8));
      const displacement=distance(anchor,row);
      const speed=displacement>radius?displacement/((t-previous.t)/1000):0;
      if(speed>0)anchor=row;
      spread(previous.t,t,(bin,seconds)=>{bin.meters+=speed*seconds;bin.tracked+=seconds;});
    }else anchor=row;
    previous={t,row};
  }
  events.sort((a,b)=>a.t-b.t);
  const live=new Set();
  let last=start;
  for(const event of events){
    if(event.t>last && live.size){
      let newest;
      for(const r of live)if(!newest || r.measured_at>newest.measured_at)newest=r;
      spread(last,event.t,(bin,seconds)=>{
        bin.active+=seconds*newest.activity_seconds/newest.interval_seconds;
        bin.covered+=seconds*newest.coverage_seconds/newest.interval_seconds;
      });
    }
    if(event.open)live.add(event.row);else live.delete(event.row);
    last=event.t;
  }
  return bins;
}
function graph(bins,activity,referenceValues=[]){
  const vals=bins.map(b=>activity?(b.covered?100*b.active/b.covered:null):(b.tracked?b.meters:null));
  const max=activity?100:Math.max(1,...[...vals,...referenceValues].filter(x=>x!=null));
  const x0=48,w=700,base=102,height=83,slot=w/bins.length;
  const label=b=>bins.length===7?dateAt(b.ts).slice(5):clock(b.ts);
  let svg='';
  for(const part of [0,.5,1]){
    const y=base-part*height;
    svg+=`<line x1="${x0}" x2="${x0+w}" y1="${y}" y2="${y}"/><text x="42" y="${y+4}" text-anchor="end">${Number((max*part).toFixed(1))}</text>`;
  }
  vals.forEach((v,i)=>{
    const x=x0+i*slot;
    if(v!=null){
      const bar=Math.max(2,height*v/max);
      svg+=`<rect x="${x+slot*.1}" y="${base-bar}" width="${slot*.8}" height="${bar}"><title>${label(bins[i])} · ${v.toFixed(1)} ${activity?'%':'m'}</title></rect>`;
    }
    const ref=referenceValues[i];
    if(ref!=null){
      const y=base-height*ref/max;
      svg+=`<line class="reference-tick" x1="${x+slot*.07}" x2="${x+slot*.93}" y1="${y}" y2="${y}"><title>過去平均 ${ref.toFixed(1)} ${activity?'%':'m'}</title></line>`;
    }
    if(i%Math.ceil(bins.length/7)===0)svg+=`<text x="${x+2}" y="121">${label(bins[i])}</text>`;
  });
  const title=activity?'活動率（%）':'GPS推定移動距離（m）';
  return `<figure class="analysis-plot ${activity?'activity':'movement'}"><figcaption>${title}</figcaption><svg viewBox="0 0 760 128" role="img" aria-label="${title}">${svg}</svg>${vals.every(v=>v==null)?'<p>集計できる測定データがありません</p>':''}</figure>`;
}
export function analysisBody(bins, showGraphs=true){
  const totals=bins.reduce((a,b)=>({active:a.active+b.active,covered:a.covered+b.covered,meters:a.meters+b.meters,tracked:a.tracked+b.tracked}),{active:0,covered:0,meters:0,tracked:0});
  const {active,covered,tracked}=totals;
  const cards=[['活動率',pct(active,covered)],['推定移動距離',tracked?meters(totals.meters):'—'],['活動時間',covered?duration(active):'—'],['活動を測定できた時間',duration(covered)]];
  const label=b=>bins.length===7?dateAt(b.ts):clock(b.ts);
  const durationMs=bins.length>1?bins[1].ts-bins[0].ts:DAY;
  const complete=b=>b.ts+durationMs<=Date.now();
  const comparable=bins.filter(b=>complete(b) && b.covered>=durationMs/1000*.7);
  const peak=comparable.reduce((best,b)=>!best||b.active/b.covered>best.active/best.covered?b:best,null);
  const longest=bins.filter(b=>b.tracked>0).reduce((best,b)=>!best||b.meters>best.meters?b:best,null);
  const notes=[];
  if(peak)notes.push(`測定時間が7割以上の区間で、活動率が最も高いのは ${label(peak)}（${pct(peak.active,peak.covered)}）です。`);
  else notes.push('活動率のピークを比較するには、まだ測定時間が足りません。');
  if(longest)notes.push(`記録された移動距離が最も長い区間は ${label(longest)}（${meters(longest.meters)}）です。`);
  return `<div class="analysis-kpis">${cards.map(([k,v])=>`<div><small>${k}</small><strong>${v}</strong></div>`).join('')}</div>
    <p class="analysis-note">${notes.join(' ')}</p>
    ${showGraphs?graph(bins,true)+graph(bins,false):''}
    <p class="sub">活動率は活動時間 ÷ 測定できた時間。移動距離は測位の揺れを除いて集計し、長い欠測や再起動をまたぐ区間は含めません。</p>
    <details><summary>時間帯別の数値（JST）</summary><div class="scroll"><table class="log-table"><thead><tr>${['期間','活動率','活動時間','測定時間','推定距離','有効測位点'].map(x=>'<th>'+x+'</th>').join('')}</tr></thead><tbody>
    ${bins.map(b=>`<tr><td>${label(b)}</td><td>${pct(b.active,b.covered)}</td><td>${b.covered?duration(b.active):'—'}</td><td>${duration(b.covered)}</td><td>${b.tracked?meters(b.meters):'—'}</td><td>${b.fixes}</td></tr>`).join('')}</tbody></table></div></details>`;
}

const avg = values => values.length ? values.reduce((sum,n)=>sum+n,0)/values.length : null;
const ratioOf = b => b.covered ? 100*b.active/b.covered : null;
const signed = (n,unit) => n==null?'—':(n>0?'+':'')+n.toFixed(1)+unit;
const percent = n => n==null?'—':n.toFixed(1)+'%';

function reference(samples, seconds){
  const activity=samples.filter(b=>b.covered>=seconds*.7).map(ratioOf);
  const distances=samples.filter(b=>b.tracked>=seconds*.7).map(b=>b.meters);
  return {rate:avg(activity),distance:avg(distances),activityDays:activity.length,distanceDays:distances.length};
}
function sumBins(bins){
  return bins.reduce((sum,b)=>{
    for(const k of ['covered','active','meters','tracked','fixes'])sum[k]+=b[k];
    return sum;
  },{covered:0,active:0,meters:0,tracked:0,fixes:0});
}

export function maintenance(records,day,step,now=Date.now()){
  const count=DAY/step, midnight=Date.parse(day+'T00:00:00+09:00');
  const all=summarize(records,midnight-7*DAY,8*count,step,now);
  const past=Array.from({length:7},(_,i)=>all.slice(i*count,(i+1)*count));
  const bins=all.slice(7*count);
  const comparisons=bins.map((b,i)=>{
    const ref=reference(past.map(d=>d[i]),step/1000);
    const complete=b.ts+step<=now;
    const rateDiff=complete && b.covered>=step*.7/1000 && ref.rate!=null ? ratioOf(b)-ref.rate:null;
    const distanceDiff=complete && b.tracked>=step*.7/1000 && ref.distance!=null ? b.meters-ref.distance:null;
    return {...ref,rateDiff,distanceDiff};
  });
  const selected=records.filter(r=>{const t=Date.parse(r.measured_at);return t>=midnight && t<midnight+DAY && t<=now;});
  const lags=selected.map(r=>(Date.parse(r.ingested_at)-Date.parse(r.measured_at))/1000).filter(n=>Number.isFinite(n)&&n>=0).sort((a,b)=>a-b);
  const elapsed=Math.max(0,Math.min(DAY,now-midnight))/1000;
  const total=sumBins(bins);
  const byDay=reference(past.map(sumBins),DAY/1000);
  return {day,bins,comparisons,byDay,total,elapsed,received:selected.length,
    validFixes:total.fixes,lag95:lags.length?lags[Math.ceil(.95*lags.length)-1]:null,lagCount:lags.length};
}

function comparisonRows(report){
  return report.bins.map((b,i)=>{
    const r=report.comparisons[i];
    return [clock(b.ts),percent(ratioOf(b)),percent(r.rate),signed(r.rateDiff,' pt'),r.activityDays,
      b.tracked?meters(b.meters):'—',r.distance==null?'—':meters(r.distance),signed(r.distanceDiff,' m'),r.distanceDays];
  });
}
const comparisonColumns=['時刻（JST）','活動率','平均活動率','差','比較日数（活動）','推定距離','平均距離','差（距離）','比較日数（距離）'];
export function comparisonCSV(report){
  return [['日付',...comparisonColumns],...comparisonRows(report).map(row=>[report.day,...row])].map(row=>row.join(',')).join('\r\n');
}
export function maintenanceBody(report){
  const {byDay}=report;
  const kv=(label,value)=>`<div><small>${label}</small><strong>${value}</strong></div>`;
  return `<section class="maintenance"><h3>普段との比較</h3><p class="sub">${report.day}（JST）と、その前7日間。同じ牛の測定・追跡時間が各区間の70%以上ある日を、指標別に平均しています。</p>
    <div class="analysis-kpis">${kv('過去の日平均活動率 · '+byDay.activityDays+'日',percent(byDay.rate))}
    ${kv('過去の1日平均距離 · '+byDay.distanceDays+'日',byDay.distance==null?'—':meters(byDay.distance))}</div>
    <p class="sub">棒は選択日、白い横線は同じ時間帯の過去平均。途中の区間や記録不足の区間は差を保留します。</p>
    ${graph(report.bins,true,report.comparisons.map(r=>r.rate))}${graph(report.bins,false,report.comparisons.map(r=>r.distance))}
    <details><summary>時間帯別の平均・差・比較日数</summary><div class="scroll"><table class="log-table"><thead><tr>${comparisonColumns.map(v=>'<th>'+v+'</th>').join('')}</tr></thead><tbody>
    ${comparisonRows(report).map(r=>'<tr>'+r.map(v=>'<td>'+v+'</td>').join('')+'</tr>').join('')}</tbody></table></div></details>
    <button class="button small" id="download-comparison">比較表をCSV保存</button>
    </section>`;
}
export function measurementQuality(report){
  const {total,elapsed}=report;
  const kv=(label,value)=>`<div><small>${label}</small><strong>${value}</strong></div>`;
  return `<div class="analysis-kpis">
    ${kv('活動の測定カバー率',pct(total.covered,elapsed))}${kv('GPSの追跡カバー率',pct(total.tracked,elapsed))}
    ${kv('有効測位／受信件数',report.validFixes+' / '+report.received)}
    ${kv('AWS到着の遅延 P95 · '+report.lagCount+'件',report.lag95==null?'—':duration(report.lag95))}</div>`;
}

export function deviceTelemetry(rows,start,count,step,tab){
  const radio=tab==='radio';
  const metrics=radio?[['lora_rssi_dbm','受信強度 RSSI','dBm'],['lora_snr_db','信号対雑音比 SNR','dB']]:[['battery_percent','首輪の電池残量','%']];
  if(!radio && rows.some(row=>Number.isFinite(row.battery_voltage_v)))metrics.push(['battery_voltage_v','電池電圧（未校正）','V']);
  const series=metrics.map(([field,label,unit])=>{
    const bins=Array.from({length:count},()=>({sum:0,n:0,min:Infinity,max:-Infinity}));
    let latest=null,stamp='',minimum=Infinity;
    for(const row of rows){
      const i=Math.floor((Date.parse(row.measured_at)-start)/step),v=row[field];
      if(!bins[i] || !Number.isFinite(v))continue;
      const b=bins[i];b.n++;b.sum+=v;b.last=v;b.min=Math.min(b.min,v);b.max=Math.max(b.max,v);
      minimum=Math.min(minimum,v);latest=v;stamp=row.measured_at;
    }
    const format=n=>Number.isFinite(n)?Number(n.toFixed(unit==='V'?3:1))+' '+unit:'—';
    const values=bins.map(b=>b.n?(radio?b.sum/b.n:b.last):null);
    const timestamp=stamp?dateAt(Date.parse(stamp))+' '+clock(Date.parse(stamp))+' JST':'';
    let plot='<p>この期間の測定値はありません。</p>';
    if(latest!==null){
      const valid=bins.filter(b=>b.n);
      const voltage=unit==='V';
      const low=voltage?Math.floor(Math.min(...valid.map(b=>b.min))*10)/10:radio?Math.floor(Math.min(...valid.map(b=>b.min))/5)*5:0;
      const high=voltage?Math.max(low+0.1,Math.ceil(Math.max(...valid.map(b=>b.max))*10)/10):radio?Math.max(low+5,Math.ceil(Math.max(...valid.map(b=>b.max))/5)*5):100;
      const y=v=>98-78*(v-low)/(high-low),width=680/count;
      let path='',dots='',continuous=false;
      values.forEach((v,i)=>{
        if(v===null){continuous=false;return;}
        const x=56+(i+.5)*width;
        path+=(continuous?' L':' M')+x+' '+y(v);continuous=true;
        dots+=`<circle cx="${x}" cy="${y(v)}" r="2.8"><title>${format(v)}（${bins[i].n}件）</title></circle>`;
      });
      const axes=[low,(low+high)/2,high].map(v=>`<line x1="54" x2="740" y1="${y(v)}" y2="${y(v)}"/><text x="49" y="${y(v)+3}" text-anchor="end">${v}</text>`).join('');
      const times=bins.map((b,i)=>i%Math.ceil(count/7)?'':`<text x="${54+i*width}" y="119">${count===7?dateAt(start+i*step).slice(5):clock(start+i*step)}</text>`).join('');
      plot=`<svg viewBox="0 0 760 128" role="img" aria-label="${label}の推移">${axes}<path d="${path}"/>${dots}${times}</svg>`;
    }
    return `<figure class="analysis-plot device-plot"><figcaption>${label}（${unit}）</figcaption><p>期間内の最新 <strong>${format(latest)}</strong>　最低 ${format(minimum)}　${timestamp}</p>${plot}</figure>`;
  }).join('');
  return `<section class="device-health"><div class="layer-switch" role="group" aria-label="機器管理の表示">
    <button type="button" data-device-tab="battery" aria-pressed="${!radio}">バッテリー</button><button type="button" data-device-tab="radio" aria-pressed="${radio}">LoRa通信</button></div>
    <p class="sub">${dateAt(start)} ～ ${dateAt(start+(count-1)*step)}（JST） · ${step===DAY?'日別':step===DAY/24?'1時間ごと':'15分ごと'} · ${radio?'親機で受信したパケットの平均値':'各区間の最終測定値'}</p>${series}</section>`;
}
