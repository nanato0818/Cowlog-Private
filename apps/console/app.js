import {demoWeek} from '/demo.js';
import {DAY, dateAt, summarize, trackRows, usableRoutePoint, analysisBody, maintenance, maintenanceBody, comparisonCSV, deviceTelemetry, measurementQuality} from '/analysis.js';
import {mapPanel, mountFarmMap, releaseFarmMap, resetRouteCamera} from '/farm-map.js';
const main = document.querySelector('#main');
const views = {overview:'全体状況', collars:'データ分析', devices:'端末モニター', logs:'イベントログ', history:'測定記録・経路', registry:'首輪管理', settings:'設定・診断'};
const sectionNames = {overview:'OVERVIEW', logs:'EVENT LOG', collars:'DATA ANALYTICS', devices:'DEVICE TELEMETRY', history:'MEASUREMENT LOG', registry:'COLLAR REGISTRY', settings:'CONFIGURATION'};
const statuses = {pending_attachment:['装着待ち',''], normal:['通常','good'], check:['要確認','bad'], disconnected:['通信途絶','bad'], insufficient:['データ不足','warn'], learning:['記録中',''], locating:['測位待ち',''], no_data:['初回受信待ち',''], unknown:['判定準備中','warn']};
const styles = {unknown:'未設定', holstein:'白黒', brown:'茶色', black:'黒色'};
const dateFormat = new Intl.DateTimeFormat('ja-JP', {timeZone:'Asia/Tokyo', year:'numeric', month:'2-digit', day:'2-digit', hour:'2-digit', minute:'2-digit', second:'2-digit', hourCycle:'h23'});
const dayFormat = new Intl.DateTimeFormat('sv-SE', {timeZone:'Asia/Tokyo', year:'numeric', month:'2-digit', day:'2-digit'});
const demoMode=new URLSearchParams(location.search).get('demo')==='1';
const referenceDay=dayFormat.format(new Date(Date.now()-DAY));
const demo=demoMode?demoWeek(referenceDay):null;
const today = () => demoMode?referenceDay:dayFormat.format(new Date());
const esc = (value) => String(value ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const time = (value) => value && Number.isFinite(Date.parse(value)) ? dateFormat.format(new Date(value)) : '—';
const valueWithUnit = (value, unit) => Number.isFinite(value) ? value + unit : '—';
const badge = (status) => {
  const [label, color] = statuses[status] ?? statuses.unknown;
  return `<span class="badge ${color}">${label}</span>`;
};
const collarName = (c) => c.name || c.number || c.device_id;
const hasFix = (m) => Number.isFinite(m?.latitude) && Number.isFinite(m?.longitude);
let routeCow='', routeDay=today(), routeRows=[], routeStatus='', routeRequest=0, fitRoute=false;
async function selectRoute(id, focus=true){
  const request=++routeRequest;
  routeCow=id;
  routeRows=[];
  routeStatus=id?'経路を読み込み中…':'';
  render();
  if(!id)return;
  try{
    const result=await api('/v1/cows/'+encodeURIComponent(id)+'/history?date='+encodeURIComponent(routeDay));
    if(request!==routeRequest)return;
    routeRows=result.measurements.slice().sort((a,b)=>Date.parse(a.measured_at)-Date.parse(b.measured_at));
    const n=trackRows(routeRows).filter(usableRoutePoint).length;
    routeStatus=n===0?'この日に有効な測位記録はありません。':n===1?'測位は1点のみです。':'';
    fitRoute=focus && n>0;
  }catch(error){if(request===routeRequest)routeStatus='経路を取得できませんでした。'+error.message;}
  if(request===routeRequest && activeView()==='overview')render();
}
let cows = [], collars = [], areas = [], rows = [];
let fault = '', historyFault = '', historyLoading = false, updating = false, lastSync = '';
let historyBins=[], historyCandidates=[], historyVersion='', selectedQuarter='';
const jstClock=new Intl.DateTimeFormat('ja-JP',{timeZone:'Asia/Tokyo',hour:'2-digit',minute:'2-digit',hourCycle:'h23'});
let trialReport=null, routeLayer='both';
const reasonNames={missing:'未測位',quality:'精度・重複',short:'連続点不足',spike:'位置飛び',
  loop:'往復・方向の乱れ',speed:'速度の急変',sparse:'長い周期',gap:'欠測',restart:'再起動',uncertain:'判定保留'};

function comparisonPanel(){
  const r=trialReport;
  if(!r || !r.samples)return '';
  const percent=n=>(100*n).toFixed(1)+'%';
  const timeSpan=n=>n<60?n+'秒':Math.floor(n/60)+'分';
  const rate=m=>m.status==='insufficient'?'データ不足':percent(m.rate)+(m.status==='reference'?'（参考）':'');
  const distance=(m,display)=>display?(m.metres>=1000?(m.metres/1000).toFixed(2)+' km':Math.round(m.metres)+' m'):'—';
  const reasons=Object.entries(r.reasons).sort((a,b)=>b[1]-a[1])
    .map(([reason,n])=>'<span>'+esc(reasonNames[reason]||reason)+' <b>'+n+'件</b></span>').join('');
  const {current,trial,seconds}=r;
  const values=[['移動距離',distance(current,current.metres||current.covered_s),distance(trial,r.linked)],
    ['判定時間の割合',percent(current.coverage),percent(trial.coverage)],
    ['活動率',rate(current),rate(trial)]];
  const states=[['歩行',seconds.walking],['緩やかな移動',seconds.slow],['滞在',seconds.staying],['判定不能',r.unknown_s]];
  const body='<div class="trial-body"><div class="trial-values"><span>集計対象 '+r.samples+'件</span><span>現行</span><span>試算</span>'+
    values.map(([label,before,after])=>'<span>'+label+'</span><b>'+before+'</b><b>'+after+'</b>').join('')+
    '</div><div class="trial-states"><div class="trial-strip" aria-hidden="true">'+
    states.map(([,n])=>'<i style="width:'+100*n/Math.max(1,r.elapsed_s)+'%"></i>').join('')+'</div><div class="trial-key">'+
    states.map(([label,n])=>'<span>'+label+' <b>'+timeSpan(n)+'</b></span>').join('')+'</div>'+
    '<div class="trial-caption">試算で移動と判定した区間のみ加算。判定時間が40%未満の活動率は表示しません。</div>'+
    (reasons?'<details><summary>判定不能の内訳</summary><div class="trial-reasons">'+reasons+'</div></details>':'')+
    '</div></div>';
  const profile=r.hours?.length?'<details class="trial-hour"><summary>時間帯別の試算・普段との比較</summary><div class="trial-hour-body">'+hourlyTrial(r)+'</div></details>':'';
  return panel('活動判定の比較',body+profile,'<span class="sub">選択日全体 · 試算は通知対象外</span>');
}


function hourlyTrial(r,days=null){
  const fmt=(n,unit)=>Number.isFinite(n)?n+unit:'—';
  const pct=n=>(100*n).toFixed(1)+'%';
  const median=values=>{
    if(values.length<3)return '—';
    const v=values.sort((a,b)=>a-b),i=Math.floor(v.length/2);
    return pct(v.length%2?v[i]:(v[i-1]+v[i])/2);
  };
  const hours=r.hours.map(slot=>{
    const refs=(days||[]).map(d=>d.find(h=>h.hour===slot.hour))
      .filter(h=>h && h.elapsed_s===3600 && h.status==='ready');
    const rate=slot.status==='insufficient'?'—':pct(slot.rate)+(slot.status==='reference'?' 参考':'');
    return '<tr>'+[slot.hour+'時',pct(slot.coverage),rate,slot.covered_s?Math.round(slot.metres)+' m':'—',
      fmt(slot.speed,' m/s'),fmt(slot.drift,' m'),slot.excluded+'件',days?median(refs.map(h=>h.rate))+'（'+refs.length+'日）':'—']
      .map(v=>'<td>'+esc(v)+'</td>').join('')+'</tr>';
  }).join('');
  return '<div class="trial-help">'+(days?'直近7日の同時刻で判定時間70%以上の日を使用（3日以上で中央値を表示）':
    '<button class="button small" id="trial-reference">過去7日と比較</button>')+
    '<span>滞在時のずれは連続する測位間の距離の中央値。3区間未満は非表示。</span></div>'+
    table(['日本時間','判定時間の割合','活動率','加算距離','移動時の速度','滞在時のずれ','除外点','普段の活動率'],hours);
}

async function loadTrialReference(button){
  const report=trialReport, id=chosen, date=day;
  button.disabled=true;button.textContent='集計中…';
  const days=[];
  try{
    const midnight=Date.parse(date+'T00:00:00+09:00');
    for(let n=1;n<=7;n++){
      if(!button.isConnected || trialReport!==report)return;
      const before=midnight-(n-1)*DAY;
      if(before<=Date.parse(report.recording_start))break;
      const result=await api('/v1/cows/'+encodeURIComponent(id)+'/history?motion=profile&date='+dateAt(before-DAY));
      if(result.recording_start!==report.recording_start || result.version!==report.version || !Array.isArray(result.hours))throw Error();
      days.push(result.hours);
    }
    if(button.isConnected && trialReport===report)button.closest('.trial-hour-body').innerHTML=hourlyTrial(report,days);
  }catch{
    button.textContent='比較を再試行';button.disabled=false;
  }
}

function trialControls(){
  if(!trialReport?.samples)return '';
  return '<div class="trial-controls"><label>経路<select id="trial-layer">'+
    [['both','重ねて表示'],['current','現行のみ'],['trial','試算のみ']].map(([k,s])=>
      '<option value="'+k+'" '+(routeLayer===k?'selected':'')+'>'+s+'</option>').join('')+
    '</select></label><span>現行</span><span>試算</span>'+
    (!trialReport.legs.length?'<small>試算での移動区間なし</small>':'')+'</div>';
}

function trialLegs(){
  if(!trialReport || routeLayer==='current')return null;
  const start=Date.parse(selectedQuarter);
  return trialReport.legs.filter(([index])=>{
    const at=Date.parse(rows[index]?.measured_at);
    return !selectedQuarter || (at>=start && at<start+900000);
  });
}

function quarterControls(){
  if(!historyBins.length)return '';
  const bin=historyBins.find(b=>b.start===selectedQuarter);
  const span=s=>Math.floor(s/60)+'分'+(s%60?s%60+'秒':'');
  return `<div class="toolbar panel-body"><label>判定区間（JST）<select id="history-quarter"><option value="">一日全体</option>${historyBins.map(b=>`<option value="${esc(b.start)}" ${b===bin?'selected':''}>${jstClock.format(Date.parse(b.start))} から</option>`).join('')}</select></label>
    ${bin?`<span>移動 <b>${span(bin.moving_seconds)}</b></span><span>滞在 <b>${span(bin.staying_seconds)}</b></span><span>判定不能 <b>${span(bin.unknown_seconds)}</b></span>`:''}
    <small class="sub">${esc(historyVersion)}</small></div>`;
}
function historyMapRows(){
  if(!selectedQuarter)return rows;
  const start=Date.parse(selectedQuarter);
  return rows.filter(r=>Date.parse(r.measured_at)>=start && Date.parse(r.measured_at)<start+900000);
}
let chosen = '', day = today(), historySequence = 0, filter = '', filterStatus = '';


const activeView = () => Object.hasOwn(views, location.hash.slice(1)) ? location.hash.slice(1) : 'overview';

async function api(path, method='GET', body) {
  if(demo){
    if(method!=='GET')throw new Error('デモは閲覧専用です');
    if(path==='/v1/dashboard')return {cows:demo.cows, notices:demo.cows.filter(c=>c.status==='check').map(c=>({cow_id:c.id, at:c.latest_measured_at, category:'check', title:c.name+'が要確認です', comment:c.reason}))};
    if(path==='/v1/collars')return {collars:demo.cows};
    const url=new URL(path,location.origin);
    const match=url.pathname.match(/^\/v1\/cows\/([^/]+)\/history$/);
    if(match){
      const date=url.searchParams.get('date'), measurements=demo.history(match[1],date);
      const start=Date.parse(date+'T00:00:00+09:00');
      const bins=summarize(measurements,start,96,900000).map((b,i)=>({
        start:new Date(start+i*900000).toISOString(),moving_seconds:Math.round(b.active),
        staying_seconds:Math.round(b.covered)-Math.round(b.active),unknown_seconds:900-Math.round(b.covered)
      }));
      return {measurements,quarters:bins,activity_version:'デモ',activity_candidates:[]};
    }
  }
  const resp = await fetch('/api' + path, {method,
    headers: body ? {'Content-Type':'application/json'} : {},
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await resp.json();
  if (!resp.ok) throw new Error(data.error || `HTTP ${resp.status}`);
  return data;
}

function panel(title, body, action='') {
  return `<section class="panel"><div class="panel-head"><h2>${title}</h2>${action}</div>${body}</section>`;
}
const empty = (message) => `<p class="empty">${esc(message)}</p>`;
const collarLink = (c, label=collarName(c)) => `<a class="table-link" href="#collars" data-collar="${esc(c.id ?? c.device_id)}">${esc(label)}</a>`;
function table(head, body) {
  return `<div class="scroll"><table class="log-table"><thead><tr>${head.map(x=>`<th scope="col">${x}</th>`).join('')}</tr></thead><tbody>${body}</tbody></table></div>`;
}
function metrics(items) {
  return `<div class="metrics">${items.map(([label,n,style])=>`<div class="metric ${style ?? ''}"><span class="metric-top">${label}</span><strong class="metric-value">${n}</strong></div>`).join('')}</div>`;
}
// This view follows the physical test collar even if the operator changes its number.
const rangeTest = !demoMode && new URLSearchParams(location.search).get('test') === 'range';
const rangeDevice = 'collar-C879197E9EC4';
let rangePacket = null, rangeNumber = '', rangeBusy = false, rangeError = false, rangeLoaded = false;

function rangeCards() {
  const m = rangePacket;
  const fixed = hasFix(m);
  const age = (Date.now() - Date.parse(m?.received_at)) / 1000;
  const late = Number.isFinite(age) && age > Math.max(12, 4 * (m?.interval_seconds || 3));
  const state = rangeError ? '取得失敗' : late ? '受信が途絶えています' :
    m ? '受信' : rangeLoaded ? '未受信' : '取得中';
  const signal = (n,unit) => Number.isFinite(n) ? n + '<small> ' + unit + '</small>' : '—';
  const card = (label,value,note,kind='') => `<article class="metric ${kind}"><span class="metric-top">${label}</span><strong class="metric-value">${value}</strong><span class="metric-foot">${note}</span></article>`;
  const id = rangeNumber ? '首輪 ' + esc(rangeNumber) : 'テスト子機';
  const pair = fixed ? `<span>緯度 ${m.latitude.toFixed(6)}°</span><span>経度 ${m.longitude.toFixed(6)}°</span>` : '—';
  const accuracy = Number.isFinite(m?.gps_accuracy_m) ? '精度 ' + m.gps_accuracy_m + ' m' : '';
  const dilution = Number.isFinite(m?.hdop) ? 'HDOP ' + m.hdop : '';
  const gpsDetail = [Number.isFinite(m?.satellites) ? '使用衛星 ' + m.satellites + ' 基' : '', accuracy, dilution].filter(Boolean).join(' · ');
  return card('LoRa 受信強度',signal(m?.lora_rssi_dbm,'dBm'),id+' → 親機','range-signal') +
    card('LoRa 信号対雑音比',signal(m?.lora_snr_db,'dB'),state+' · '+time(m?.received_at),late || rangeError ? 'range-stale' : '') +
    card('GPS 測位',m ? fixed ? '測位あり' : '未測位' : '—',gpsDetail || '衛星数 —') +
    card('GPS 座標',pair,fixed ? '測定 '+time(m.measured_at) : '今回の測位点なし','range-position');
}

async function updateRange() {
  if (!rangeTest || rangeBusy || document.hidden || activeView() !== 'overview') return;
  rangeBusy = true;
  try {
    const data = await api('/v1/cows/'+rangeDevice+'/latest');
    rangePacket = data.measurement;
    rangeNumber = data.number;
    rangeError = false;
    rangeLoaded = true;
  } catch {
    rangeError = true;
  } finally {
    rangeBusy = false;
    const cards = document.getElementById('range-cards');
    if (cards) cards.innerHTML = rangeCards();
  }
}
function overview() {
  const problems = cows.filter(c=>['check','disconnected','insufficient'].includes(c.status));
  const controls=`<div class="route-tools toolbar"><label>移動経路<select id="route-cow"><option value="">全頭の位置</option>
    ${cows.map(c=>`<option value="${esc(c.id)}" ${routeCow===c.id?'selected':''}>${esc(collarName(c))} · ${esc(c.number)}</option>`).join('')}</select></label>
    ${routeCow?`<label>対象日（JST）<input type="date" id="route-day" value="${esc(routeDay)}" max="${today()}"></label>
    <a class="table-link" href="#collars" data-collar="${esc(routeCow)}">この牛の活動を見る</a>`:''}
    <span role="status">${esc(routeStatus)}</span></div>`;
  const map = mapPanel(false,controls,Boolean(routeCow));
  const attention = panel('確認が必要な首輪', `<div class="panel-body">${problems.length
      ? problems.map(c=>`<div class="notice-row"><div>${collarLink(c)}<p class="sub">${esc(c.reason)}</p></div>${badge(c.status)}</div>`).join('')
      : '<p class="muted">現在、確認対象はありません。</p>'}</div>`,'<a class="button small" href="#collars">すべての牛を見る</a>');
  const summary = metrics([['登録済み',collars.length],['測定受信あり',cows.filter(c=>c.latest_measured_at).length],
    ['要確認・通信途絶など',problems.length,'alert'],['未受信',collars.filter(c=>!c.last_seen_at).length]]);
  const diagnostics = rangeTest ? '<div class="metrics" id="range-cards">'+rangeCards()+'</div>' : '';
  return summary + diagnostics + attention + map;
}
let maintenanceReport=null, deviceTab='battery';
let analysisId='', analysisDay=today(), period=demoMode?'week':'hour', analysisRows=[], analysisError='', analysisBusy=false, analysisRequest=0;
function monitorRows(list){
  if(!list.length)return empty('該当する牛はいません');
  return list.map(c=>`<button type="button" class="cow-choice" data-collar="${esc(c.id)}" aria-pressed="${c.id===analysisId}">
    <span><strong>${esc(collarName(c))}</strong><small>${esc(c.number)} · ${esc(c.device_id)}</small></span>${badge(c.status)}</button>`).join('');
}
function periodControls(){
  return `<label>対象日（JST）<input type="date" id="analysis-day" value="${esc(analysisDay)}" max="${today()}"></label>
    <label>表示単位<select id="analysis-period">${[['quarter','15分ごと'],['hour','1時間ごと'],['week','直近7日・日別']].map(([v,n])=>`<option value="${v}" ${period===v?'selected':''}>${n}</option>`).join('')}</select></label>`;
}
function analysisPanel(){
  const cow=cows.find(c=>c.id===analysisId);
  if(!cow)return '';

  const controls=`<div class="toolbar">${periodControls()}
    <button class="button small" id="analysis-history">測定記録・経路</button></div>`;
  const weekly=period==='week',count=weekly?7:period==='quarter'?96:24;
  const start=Date.parse(analysisDay+'T00:00:00+09:00')-(weekly?6*DAY:0);
  maintenanceReport=analysisBusy || analysisError ? null : maintenance(analysisRows,analysisDay,period==='quarter'?DAY/96:DAY/24);
  const content=analysisBusy?empty('測定履歴を取得中…'):analysisError?empty(analysisError):analysisBody(summarize(analysisRows,start,count,weekly?DAY:DAY/count),weekly);
  return `<div id="cow-analysis">${panel(esc(collarName(cow))+' の活動',`<div class="panel-body"><p>${badge(cow.status)}　${esc(cow.reason||'測定待ち')}</p>

    ${Number.isInteger(cow.covered_seconds_2h)?`<p class="sub">直近2時間の有効記録 ${Math.floor(cow.covered_seconds_2h/60)}分 · 比較できる同時間帯 ${Number(cow.comparable_days)}日</p>`:''}
    ${cow.activity_candidate?`<p class="sub">${cow.activity_check?'活動率低下':'活動率低下の候補（判定保留）'} · ${esc(cow.activity_candidate.reason)}</p>`:''}
    ${controls}${content}${maintenanceReport?(weekly?`<details class="compare-fold"><summary>${esc(analysisDay)} の時間帯別比較</summary>${maintenanceBody(maintenanceReport)}</details>`:maintenanceBody(maintenanceReport)):''}</div>`)}</div>`;
}
async function loadAnalysis(){
  const req=++analysisRequest;
  if(!analysisId)return;
  analysisBusy=true;analysisRows=[];analysisError='';render();
  const end=Date.parse(analysisDay+'T00:00:00+09:00');
  const days=8; // Selected day, seven baseline days and a boundary sample on each side.
  const dates=Array.from({length:days+2},(_,i)=>dateAt(end+(i-days)*DAY)).filter(d=>d<=today());
  try{
    const batches=await Promise.all(dates.map(d=>api('/v1/cows/'+encodeURIComponent(analysisId)+'/history?date='+d)));
    if(req===analysisRequest)analysisRows=batches.flatMap(b=>b.measurements).sort((a,b)=>Date.parse(a.measured_at)-Date.parse(b.measured_at));
  }catch(error){if(req===analysisRequest)analysisError='分析データを取得できませんでした。'+error.message;}
  finally{if(req===analysisRequest){analysisBusy=false;if(['collars','devices'].includes(activeView()))render();}}
}
function monitor() {
  const list = monitorList();
  return '<div class="monitor-layout">' + panel('牛を選択',`<div class="panel-body toolbar">
      <label>検索<input id="filter" value="${esc(filter)}" placeholder="名前・番号・首輪ID"></label>
      <label>状態<select id="filter-status"><option value="">すべて</option>
      ${Object.entries(statuses).filter(([k])=>cows.some(c=>c.status===k)).map(([key,[label]])=>`<option value="${key}" ${key===filterStatus?'selected':''}>${label}</option>`).join('')}
      </select></label></div><div id="monitor-results">${monitorRows(list)}</div>`) + analysisPanel() + '</div>';
}
let notices = [], devicePackets = new Map(), gatewayVersions = [], monitorWarning = '';
let monitorRequest = 0, gatewayPoll = null;
async function loadDevices(){
  const request=++monitorRequest;
  try{
    const snapshot=demoMode?{
      gateway_poll_at:null, devices:[{id:'gateway-demo'}],
      collars:demo.cows.map(c=>{
        const measurement=demo.history(c.id,today()).at(-1);
        return {id:c.id,measurement,radio_received_at:measurement?.received_at};
      })
    }:await api('/v1/device-monitor');
    if(request!==monitorRequest)return;
    devicePackets=new Map(snapshot.collars.map(row=>[row.id,row]));
    gatewayVersions=snapshot.devices;
    gatewayPoll=snapshot.gateway_poll_at;
    monitorWarning='';
  }catch{
    if(request!==monitorRequest)return;
    monitorWarning='端末情報を更新できませんでした。';
  }
  if(activeView()==='devices')render();
}
function deviceCards(){
  const field=(label,value)=>`<dt>${esc(label)}</dt><dd>${esc(value??'—')}</dd>`;
  const group=(title,body)=>`<section class="terminal-section"><h3>${title}</h3><dl>${body}</dl></section>`;
  const elapsed=(from,to)=>{
    const seconds=(Date.parse(to)-Date.parse(from))/1000;
    return Number.isFinite(seconds) && seconds>=0 ? valueWithUnit(Math.round(seconds),' 秒') : '—';
  };
  const card=(id,name,subtitle,status,signal,fields,action='')=>{
    const bars=Number.isFinite(signal)?(signal>=-85?3:signal>=-105?2:1):0;
    return `<article class="terminal-card"><header><code>${esc(id)}</code><span class="terminal-status">${esc(status)}</span></header>
      <div class="signal"><span class="signal-bars" aria-hidden="true">${[1,2,3].map(n=>`<i class="${n<=bars?'lit':''}"></i>`).join('')}</span>${esc(Number.isFinite(signal)?signal+' dBm':'未取得')}</div>
      <h2>${esc(name)}</h2><p>${esc(subtitle)}</p>${fields}${action}</article>`;
  };
  const packets=[...devicePackets.values()];
  const newest=(values)=>values.filter(v=>Number.isFinite(Date.parse(v))).sort((a,b)=>Date.parse(b)-Date.parse(a))[0];
  const fleet=group('牧場全体の通信',field('親機の最終設定照会',time(gatewayPoll))+
    field('首輪の最終LoRa受信',time(newest(packets.map(r=>r.radio_received_at))))+
    field('登録首輪',valueWithUnit(collars.length,' 台'))+
    field('測定記録がある首輪',valueWithUnit(packets.filter(r=>r.measurement).length,' 台')));
  const gateways=(gatewayVersions.length?gatewayVersions:[{id:'GATEWAY'}]).map((g,index)=>card(g.id,'親機','Wi-Fi ゲートウェイ',g.reported!=null?'ファーム報告あり':'稼働状態未取得',g.diagnostics?.wifi_rssi_dbm,
    group('端末・更新',field('ファームウェア',g.reported)+field('OTA予約版',g.desired||'予約なし')+field('Wi-Fi RSSI',valueWithUnit(g.diagnostics?.wifi_rssi_dbm,' dBm'))+
        field('AWS送信待ち',valueWithUnit(g.diagnostics?.pending_uploads,' 件'))+field('診断更新時刻',time(g.diagnostics?.at)))+(index===0?fleet:'')));
  const children=collars.map(c=>{
    const id=c.device_id, row=devicePackets.get(id), m=row?.measurement, cow=cows.find(x=>x.id===id);
    const action=cow?`<button class="button small" data-inspect-device="${esc(id)}">電池・通信の推移を見る</button>`:'';
    const state=!devicePackets.has(id)?'取得待ち':m?'測定記録あり':'未受信';
    const position=hasFix(m)?m.latitude.toFixed(5)+', '+m.longitude.toFixed(5):'—';
    const interval=row?.interval??c.interval;
    return card(id,cow?collarName(cow):c.number,'首輪 · 管理番号 '+c.number,state,m?.lora_rssi_dbm,
      group('測定・通信',field('最終LoRa受信',time(row?.radio_received_at))+
        field('測定時刻',time(m?.measured_at))+field('この測定の親機受信',time(m?.received_at))+
        field('AWS保存',time(m?.ingested_at))+field('親機受信から保存まで',elapsed(m?.received_at,m?.ingested_at))+
        field('LoRa RSSI',valueWithUnit(m?.lora_rssi_dbm,' dBm'))+field('LoRa SNR',valueWithUnit(m?.lora_snr_db,' dB'))) +
      group('首輪の前回送信',field('ACK',row?.link?(row.link.ack?'受信確認':'応答未確認'):'—')+
        field('同じ測定の再送',valueWithUnit(row?.link?.retries,' 回'))+
        field('対象ストリーム / 連番',row?.link?row.link.boot+' / '+row.link.seq:'—')+
        field('親機での診断受信',time(row?.link?.at)))+
      group('電池・GPS',field('電池残量',valueWithUnit(m?.battery_percent,' %'))+field('電池電圧',valueWithUnit(m?.battery_voltage_v,' V'))+
        field('今回の座標',position)+field('測位衛星数',valueWithUnit(m?.satellites,' 基'))+
        field('推定測位精度',valueWithUnit(m?.gps_accuracy_m,' m'))+field('HDOP',m?.hdop))+
      group('送信設定・端末',field('実際の送信周期',valueWithUnit(m?.interval_seconds,' 秒'))+
        field('指定した周期',interval?.desired?periodLabel(interval.desired):'—')+
        field('設定の反映',interval?.revision?(interval.reported_revision===interval.revision && interval.reported===interval.desired?'反映済み':'反映待ち'):'指定なし')+
        field('ファームウェア',m?.firmware_build)+field('ストリームID',m?.stream_id)+field('シーケンス',m?.seq)),action);
  });
  return (monitorWarning?`<p class="alert-box">${esc(monitorWarning)}</p>`:'')+`<section class="terminal-grid" aria-label="端末一覧">${gateways.concat(children).join('')}</section>`;
}
function eventLog(){
  const labels={check:'要確認',communication:'通信',battery:'電池'};
  const entries=notices.slice().sort((a,b)=>Date.parse(b.at)-Date.parse(a.at));
  return panel('通知履歴',entries.length?table(['発生日時（JST）','種別','内容','対象'],entries.map(n=>{
    const cow=cows.find(c=>c.id===n.cow_id);
    const target=cow?`<a class="table-link" href="#collars" data-collar="${esc(cow.id)}" data-event-day="${esc(dateAt(Date.parse(n.at)))}">${esc(collarName(cow))}</a>`:n.cow_id?esc(n.cow_id):'<a class="table-link" href="#devices">親機</a>';
    return `<tr><td>${time(n.at)}</td><td>${esc(labels[n.category]||n.category)}</td><td><strong>${esc(n.title)}</strong><p class="sub">${esc(n.comment)}</p></td><td>${target}</td></tr>`;
  }).join('')):empty('通知履歴はありません'));
}
function devicePage(){
  return deviceCards()+deviceDetail();
}
function deviceDetail(){
  if(!cows.length)return panel('対象の首輪',empty(updating?'首輪を取得中…':'表示できる首輪がありません'));
  const weekly=period==='week', count=weekly?7:period==='quarter'?96:24, step=weekly?DAY:DAY/count;
  const start=Date.parse(analysisDay+'T00:00:00+09:00')-(weekly?6*DAY:0);
  const cow=cows.find(c=>c.id===analysisId);
  const controls=panel('対象と期間',`<div class="panel-body toolbar">
    <label>首輪<select id="device-cow">${cows.map(c=>`<option value="${esc(c.id)}" ${c.id===analysisId?'selected':''}>${esc(collarName(c))} · ${esc(c.device_id)}</option>`).join('')}</select></label>
    ${periodControls()}</div>`);
  if(analysisBusy || analysisError)return controls+panel('機器データ',empty(analysisError||'測定履歴を取得中…'));
  const record=analysisRows.filter(r=>Date.parse(r.measured_at)>=start && Date.parse(r.measured_at)<start+count*step).at(-1);
  const node=(label,id,state,detail,stamp)=>`<article><small>${label}</small><strong>${esc(id)}</strong><span>${state}</span><b>${detail}</b><time>${time(stamp)}</time></article>`;
  const quality=measurementQuality(maintenance(analysisRows,analysisDay,DAY/24));
  const topology=panel('通信トポロジー',`<div class="network-path">
    ${node('首輪',cow?.device_id,'測定'+(record?'済み':'記録なし'),(Number.isFinite(record?.battery_voltage_v)?valueWithUnit(record.battery_voltage_v,' V'):valueWithUnit(record?.battery_percent,' %')),record?.measured_at)}
    ${node('親機','LoRa受信',record?.received_at?'受信記録あり':'受信時刻未取得',valueWithUnit(record?.lora_rssi_dbm,' dBm'),record?.received_at)}
    ${node('クラウド','AWS',record?.ingested_at?'保存済み':'保存時刻未取得','HTTPS',record?.ingested_at)}</div>`,'<span class="sub">期間内の最終測定 · JST</span>');
  return controls+topology+panel('電池・通信の推移',`<div class="panel-body">${deviceTelemetry(analysisRows,start,count,step,deviceTab)}</div>`)+panel('受信・計測品質',`<div class="panel-body">${quality}</div>`,`<span class="sub">${esc(analysisDay)} · JST</span>`);
}
function monitorList(){
  const q = filter.trim().toLowerCase();
  const list = cows.filter(c=>(!filterStatus || c.status===filterStatus) &&
    [c.device_id,c.number,c.name].some(x=>String(x ?? '').toLowerCase().includes(q)));
  return list;
}
function historyPage() {
  const controls = `<form class="panel-body toolbar" id="history-form">
    <label>首輪<select name="collar" required><option value="">選択してください</option>
    ${collars.map(x=>`<option value="${esc(x.device_id)}" ${x.device_id===chosen?'selected':''}>${esc(x.number)} · ${esc(x.device_id)}</option>`).join('')}</select></label>
    <label>測定日（JST）<input name="day" type="date" value="${esc(day)}" max="${today()}" required></label>
    <button class="button primary">履歴を表示</button>
    <button type="button" class="button small" id="csv" ${rows.length?'':'disabled'}>CSVを書き出す</button></form>`;
  const map = mapPanel(true,quarterControls()+trialControls());
  const chart = panel('時間帯別の測定件数', '<canvas id="chart" class="chart" aria-label="時間帯別受信件数"></canvas>', '<span class="sub">日本時間</span>');
  const records = rows.length ? table(['測定時刻','AWS受信時刻','GPS','活動','測定可能時間','電池','詳細'],
    rows.slice(-200).reverse().map((r,i)=>`<tr><td>${time(r.measured_at)}</td><td>${time(r.ingested_at)}</td><td>${hasFix(r)?'取得済み':'—'}</td><td>${r.coverage_seconds?valueWithUnit(r.activity_seconds,'秒'):'未測定'}</td><td>${valueWithUnit(r.coverage_seconds,'秒')}</td><td>${valueWithUnit(r.battery_percent,'%')}</td><td><button class="button small" data-record="${rows.length-1-i}">JSON</button></td></tr>`).join(''))
    : empty(historyLoading ? '履歴を読み込んでいます…' : 'この日の測定記録はありません');
  return '<a class="back-link" href="#collars">← データ分析に戻る</a>'+panel('対象と期間',controls)
    + (historyFault ? `<p class="alert-box">${esc(historyFault)}</p>` : '')
    + comparisonPanel()
    + `<div class="grid-main">${map}${chart}</div>`
    + (historyCandidates.length?panel('活動率低下の判定履歴（保留を含む）',table(['判定時刻','理由'],historyCandidates.map(c=>`<tr><td>${time(c.at)}</td><td>${esc(c.reason)}</td></tr>`).join(''))):'')
    + panel('測定記録',records,`<span class="sub">${rows.length>200?'最新200件 / ':''}${rows.length}件</span>`);
}
const styleOptions=(value)=>Object.entries(styles).map(([key,label])=>`<option value="${key}" ${key===value?'selected':''}>${label}</option>`).join('');
const intervalChoices = [30, 60, 120, 300, 600];
let intervalDevice = '';
function periodLabel(seconds) {
  if (!Number.isFinite(seconds)) return '未受信';
  return seconds % 60 === 0 ? (seconds / 60) + '分' : seconds + '秒';
}
function gpsHint(seconds, wait) {
  if (!Number.isInteger(seconds) || seconds < 15 || seconds > 3600) return '';
  const limit = Math.min(wait, seconds - 3);
  const recovery = Math.min(45, seconds - 3);
  return `通常は最大${limit}秒。測位でき次第、待ち時間を切り上げます。起動直後と測位失敗が10回続くごとに最大${recovery}秒待ちます。`;
}
function updateGpsHint(form) {
  const fields = form.elements;
  if (fields.gps.disabled) return;
  const seconds = fields.preset.value === 'custom' ? Number(fields.amount.value)*Number(fields.unit.value) : Number(fields.preset.value);
  form.querySelector('[data-gps-hint]').textContent = fields.gps.validity.valid ? gpsHint(seconds, Number(fields.gps.value)) : '5〜45秒の整数を入力してください。';
}
function intervalFields(entry) {
  const setting = entry.interval || {};
  const seconds = setting.desired ?? setting.reported ?? 60;
  const custom = !intervalChoices.includes(seconds);
  return `<div class="form-grid">
    <label>対象の首輪<select name="target">${collars.map(c=>`<option value="${esc(c.device_id)}" ${c.device_id===entry.device_id?'selected':''}>${esc(c.number)} · ${esc(c.device_id)}</option>`).join('')}</select></label>
    <label>送信間隔<select name="preset">${intervalChoices.map(n=>`<option value="${n}" ${n===seconds?'selected':''}>${periodLabel(n)}</option>`).join('')}<option value="custom" ${custom?'selected':''}>カスタム</option></select></label>
    <label>GPSの通常待ち時間（秒）<input name="gps" type="number" min="5" max="45" step="1" inputmode="numeric" ${setting.gps_supported?'required value="'+Number(setting.gps_wait_seconds)+'"':'disabled placeholder="ビルド12以降で変更可"'}></label>
    </div><div class="form-grid" data-custom ${custom?'':'hidden'}>
    <label>任意の間隔<input name="amount" type="number" inputmode="decimal" step="any" value="${seconds}" ${custom?'required':'disabled'}></label>
    <label>単位<select name="unit"><option value="1">秒</option><option value="60">分</option></select></label>
    <span class="sub">15秒〜60分・1秒単位</span></div>
    <p class="sub" data-gps-hint>${setting.gps_supported?gpsHint(seconds,setting.gps_wait_seconds):'首輪からビルド12以降の測定を受信すると、GPSの待ち時間を変更できます。'}</p>
    <p class="sub">2分以上では測位点間の変化から活動率を推定します。10分を超える間隔の記録は活動低下の通知判定から除外します。</p>
    <p data-interval-status aria-live="polite">${intervalSummary(setting)}</p>
    <div class="form-bottom"><button class="button primary" type="submit">変更を予約</button><span role="status"></span></div>
    <section class="probe"><div data-debug-panel>${debugSummary(setting.debug)}</div><small data-debug-message role="status"></small></section>`;
}
function intervalSummary(s) {
  const applied = s.revision > 0 && s.reported_revision === s.revision && s.reported === s.desired;
  const label = s.revision ? (applied ? '反映済み' : '反映待ち') : '予約なし';
  const gps = s.gps_supported ? '　GPS設定 <strong>'+valueWithUnit(s.reported_gps_wait_seconds,'秒')+'</strong>' : '';
  const desiredGps = s.gps_supported && !applied && s.revision ? ' ・ GPS '+valueWithUnit(s.gps_wait_seconds,'秒') : '';
  return `<span class="badge ${s.revision ? (applied?'good':'warn') : ''}">${label}</span>　首輪の報告 <strong>${periodLabel(s.reported)}</strong>${gps}${s.revision&&!applied?'　予約 <strong>'+periodLabel(s.desired)+desiredGps+'</strong>':''} <span class="sub">最終報告 ${time(s.reported_at)}</span>`;
}
function debugSummary(d={}) {
  const sample=d.sample, on=d.until>d.server_time;
  const live=on && sample?.active && sample.session===d.revision && d.server_time-sample.at<12;
  const label=d.blocked?'電圧保護で停止':live?'受信中':on?(sample?.active?'受信待ち':'開始待ち'):'オフ';
  const metrics=live ? [
    ['LoRa',sample.rssi+' dBm'],['SNR',sample.snr100/100+' dB'],
    ['GPS',(sample.fix?'測位中':'未測位')+' · '+sample.sat+'基'],['電池',(sample.mv/1000).toFixed(3)+' V'],
    ['HDOP',sample.hdop??'—'],['推定測位精度',valueWithUnit(sample.gps_accuracy_m,' m')]
  ].map(([name,value])=>`<div><small>${name}</small><strong>${esc(value)}</strong></div>`).join(''):'';
  const note=d.blocked?'電池電圧が低いか、正常に読み取れません。':on?
    `終了予定 ${time(new Date(d.until*1000).toISOString())}（日本時間）`:'開始から最長15分。終了後は通常の周期に戻ります。';
  return `<div class="probe-head"><h3>デバッグモード</h3><span class="badge ${live?'good':on||d.blocked?'warn':''}">${label}</span></div>
    <p class="sub">選択中の首輪でGPSを連続測位し、約2秒ごとに診断データを送信します。電池消費が増えるため、低電圧時は自動停止します。</p>
    ${live?`<div class="probe-grid">${metrics}</div>`:''}
    <div class="form-bottom"><button type="button" class="button ${on?'stop-probe':''}" data-debug="${on?'stop':'start'}" data-version="${d.revision||0}">${on?'停止する':'15分間開始'}</button><span class="sub">${note}</span></div>`;
}
function renderDebug(form,setting) {
  form.querySelector('[data-debug-panel]').innerHTML=debugSummary(setting.debug);
}
main.addEventListener('click',async e=>{
  const button=e.target.closest('[data-debug]');
  if(!button)return;
  const form=button.form;
  if(form.dataset.saving)return;
  const target=form.elements.target.value;
  const message=form.querySelector('[data-debug-message]');
  const enable=button.dataset.debug==='start';
  form.dataset.saving='1';
  const controls=[...form.elements].filter(el=>!el.disabled);
  controls.forEach(el=>el.disabled=true);
  message.textContent='保存中…';
  try {
    const status=await api('/v1/collars/'+encodeURIComponent(target)+'/interval','PUT',
      {debug:enable,expected_debug_revision:Number(button.dataset.version)});
    const local=collars.find(c=>c.device_id===target);
    if(local)local.interval=status;
    if(!form.isConnected)return;
    renderDebug(form,status);
    message.textContent=enable?'次の通信で開始します。':'停止を予約しました。親機との次の通信で反映されます。';
  }catch(error){message.textContent=error.message;}
  finally{controls.forEach(el=>el.disabled=false);delete form.dataset.saving;}
});
let intervalPolling = false;
async function pollIntervals() {
  const form = document.querySelector('#interval-form');
  if (!form || document.hidden || intervalPolling) return;
  intervalPolling = true;
  try {
    const result = await api('/v1/collars');
    if (!form.isConnected || form.dataset.saving) return;
    const entry = result.collars.find(c=>c.device_id===form.elements.target.value);
    if (entry && entry.interval.revision >= Number(form.dataset.revision)) {
      const local = collars.find(c=>c.device_id===entry.device_id);
      if ((entry.interval.debug?.revision||0)<(local?.interval?.debug?.revision||0)) return;
      // Never advance the edit token under an operator's unsaved values.
      const changed = entry.interval.revision > Number(form.dataset.revision);
      const upgraded = !!entry.interval.gps_supported !== !form.elements.gps.disabled;
      if (local) local.interval = entry.interval;
      if ((changed || upgraded) && form.dataset.dirty) {
        form.querySelector('[role=status]').textContent='端末の設定が変わりました。再読み込みしてから変更してください。';
        return;
      }
      if (changed || upgraded) {
        form.innerHTML = intervalFields(entry);
      }
      renderDebug(form,entry.interval);
      if(entry.interval.debug?.sample?.active || entry.interval.debug?.blocked)
        form.querySelector('[data-debug-message]').textContent='';
      form.querySelector('[data-interval-status]').innerHTML = intervalSummary(entry.interval);
      if (entry.interval.revision && entry.interval.reported_revision === entry.interval.revision &&
          entry.interval.reported === entry.interval.desired && !form.dataset.dirty) {
        form.querySelector('[role=status]').textContent = '';
      }
      form.dataset.revision = entry.interval.revision;
    }
  } catch {
    if(form.isConnected) form.querySelector('[data-interval-status] .sub')?.replaceChildren('最新状態を取得できません');
  } finally { intervalPolling = false; }
}
let archived=[], registryFeedback='';
const registryDialog=document.querySelector('#registry-dialog');
const registryActions={register:'首輪を登録',edit:'個体情報を編集',archive:'首輪を削除',restore:'首輪を復元','recording-start':'稼働開始'};
function registry(){
  const rowsFor=(items,removed=false)=>items.map(c=>{
    const started=c.recording_started_at || (demoMode && c.latest_measured_at);
    const button=(action,label,css='')=>`<button class="button small ${css}" data-task="${action}">${label}</button>`;
    return `<article class="reg-row" data-id="${esc(c.device_id||c.id)}">
      <div><strong>${esc(c.name||c.number)}</strong><small>管理番号　${esc(c.number)}${c.profile?.breed?'　·　'+esc(c.profile.breed):''}</small></div>
      <div><span class="mono">${esc(c.device_id||c.id)}</span><small>最終受信　${time(c.last_seen_at||c.latest_measured_at)}</small></div>
      <div><span class="badge ${removed?'':started?'good':'warn'}">${removed?'削除済み':started?'稼働中':'装着待ち'}</span><small>${removed?time(c.archived_at):started?'開始　'+time(started):'装着後に稼働開始'}</small></div>
      ${demoMode?'':`<div class="reg-actions">${removed?button('restore','復元'):button('edit','編集')+(!started?button('recording-start','稼働開始','primary'):'')+button('archive','削除','danger')}</div>`}
    </article>`;
  }).join('');
  return (registryFeedback?`<p class="reg-feedback" role="status">${esc(registryFeedback)}</p>`:'')+
    panel(`登録済みの首輪　${collars.length} 台`,collars.length?rowsFor(collars):empty('登録済みの首輪はありません'),
      demoMode?'<small>デモ・閲覧専用</small>':'<button class="button primary" data-task="register">＋ 首輪を登録</button>')+
    (archived.length?`<details class="reg-archive"><summary>削除済みの首輪　${archived.length} 台</summary>${rowsFor(archived,true)}</details>`:'');
}
main.addEventListener('click',event=>{
  const action=event.target.closest('[data-task]')?.dataset.task;
  if(!action || demoMode || activeView()!=='registry')return;
  const id=event.target.closest('[data-id]')?.dataset.id;
  const c=(action==='restore'?archived:collars).find(x=>x.device_id===id);
  if(action!=='register' && !c)return;
  const p=c?.profile||{};
  const edit=action==='edit', create=action==='register';
  const instruction={
    archive:'アプリの一覧と集計から外し、削除中の測定は受け付けません。履歴と稼働開始日時は残ります。管理番号をほかの首輪で使用中は復元できません。',
    restore:'同じ牛の履歴と元の稼働状態を復元します。削除中に受信した測定は戻りません。',
    'recording-start':'牛に首輪を装着したことを確認してください。今からの測定を活動履歴と判定に使います。開始前のテスト測定は除外され、開始日時は変更できません。'
  };
  registryDialog.innerHTML=`<form><header><strong id="reg-title">${registryActions[action]}</strong><button type="button" class="button small" data-close>閉じる</button></header>
    ${c?`<p class="reg-target">${esc(c.name||'名前未登録')}　·　${esc(c.number)}　 /　${esc(id)}</p>`:''}
    ${edit||create?`<div class="form-grid">
      ${create?'<label class="wide">首輪ID（実機のID）<input name="device_id" required pattern="[A-Za-z0-9][A-Za-z0-9_.:\\-]{0,63}" placeholder="collar-XXXXXXXXXXXX"></label>':''}
      <label>管理番号（必須）<input name="number" required inputmode="numeric" pattern="[0-9]{1,12}" maxlength="12" placeholder="0001" value="${esc(c?.number)}"></label>
      <label>名前<input name="name" maxlength="40" placeholder="こむぎ" value="${esc(c?.name)}"></label>
      <label>個体識別番号（10桁）<input name="individual_number" inputmode="numeric" pattern="[0-9]{10}" maxlength="10" value="${esc(p.individual_number)}"></label>
      <label>生年月日<input type="date" name="birth_date" max="${today()}" value="${esc(p.birth_date)}"></label>
      <label>品種<input name="breed" maxlength="40" value="${esc(p.breed)}"></label>
      <label>牛のアイコン<select name="cow_style">${styleOptions(c?.cow_style||'unknown')}</select></label>
      <label class="wide">特徴・メモ<textarea name="features" maxlength="500" rows="3">${esc(p.features)}</textarea></label>
    </div><p>${create?'登録後は装着待ちになります。首輪を装着したら「稼働開始」を押してください。':'履歴はこの首輪に残ります。別の牛への付け替えには使用しないでください。'}</p>`:`<p>${instruction[action]}</p>`}
    <div role="alert"></div><footer><button type="button" class="button" data-close>キャンセル</button><button type="submit" class="button ${action==='archive'?'danger':'primary'}">${edit?'変更を保存':registryActions[action]}</button></footer></form>`;
  const form=registryDialog.querySelector('form');
  let busy=false;
  registryDialog.oncancel=e=>{if(busy)e.preventDefault();};
  form.querySelectorAll('[data-close]').forEach(b=>b.onclick=()=>registryDialog.close());
  form.onsubmit=async e=>{
    e.preventDefault();
    if(busy)return;
    const {number,name,device_id,cow_style,...profile}=Object.fromEntries(new FormData(form));
    const data=create?{number,name,device_id,cow_style,profile}:edit?
      {number,name,cow_style,profile,expected_number:c.number,expected_style:c.cow_style,expected_version:c.version}:
      {number:c.number,expected_version:c.version,expected_start:c.recording_started_at};
    busy=true;
    for(const field of form.elements)field.disabled=true;
    const msg=form.querySelector('[role=alert]');
    msg.textContent='処理中…';
    try{
      if(create)await api('/v1/collars','POST',data);
      else await api('/v1/collars/'+encodeURIComponent(id)+'/'+(edit?'number':action),'PUT',data);
      registryFeedback=(number||c.number)+'　'+({register:'登録しました（装着待ち）',edit:'個体情報を保存しました',archive:'削除しました',restore:'復元しました','recording-start':'稼働を開始しました'})[action];
      if(action==='archive'){
        if(analysisId===id){analysisId='';analysisRows=[];analysisRequest++;analysisBusy=false;}
        if(chosen===id)chosen='';
        if(routeCow===id){routeRequest++;routeCow='';routeRows=[];}
      }
      await refresh(true);
      registryDialog.close();
    }catch(error){msg.textContent=error.message;}
    finally{busy=false;for(const field of form.elements)field.disabled=false;}
  };
  registryDialog.showModal();
});

const waterPanel = () => panel('Mizulog 連携',
  '<div class="panel-body" id="water-switch" aria-live="polite">親機を確認中…</div>');
async function pollWater() {
  const box=document.querySelector('#water-switch');
  if(!box || demoMode || box.dataset.busy || box.dataset.saving)return;
  box.dataset.busy='1';
  try{
    const {devices}=await api('/v1/device-monitor');
    if(!box.isConnected || box.dataset.saving)return;
    const rows=devices.filter(d=>d.water && (d.diagnostics?.water_key_ready!=null || d.water.revision));
    if(!rows.length){box.textContent='統合親機からの報告を待っています。';return;}
    const html=rows.map(d=>{
      const {gateway,enabled,revision}=d.water;
      const state=d.diagnostics || {};
      const recent=Date.now()-Date.parse(state.at)<90000;
      const ready=state.water_key_ready===true;
      const applied=state.water_revision===revision && state.water_enabled===enabled;
      const result=!recent?'通信待ち':!ready?'キー未登録':applied?'反映済み':'反映待ち';
      const last=typeof state.water_enabled==='boolean'?(state.water_enabled?'ON':'OFF'):'未確認';
      return '<div class="form-bottom"><strong>'+esc(gateway)+'</strong><span>設定 '+(enabled?'ON':'OFF')+' ・ '+result+'</span>'+
        '<button type="button" class="button '+(enabled?'':'primary')+'" data-water="'+esc(gateway)+'" data-rev="'+revision+'" data-next="'+(!enabled)+'" '+(!enabled && (!ready || !recent || !applied)?'disabled':'')+'>Mizulogを'+(enabled?'OFF':'ON')+'にする</button></div>'+
        '<small>親機の最終報告　'+last+' ／ '+esc(time(state.at))+' ／ '+(ready?'キー登録済み':'キー未確認')+'</small>';
    }).join('')+'<p>切り替えは通常15秒ほどで反映されます。Cowlogの受信は続きます。</p>';
    if(box.dataset.html!==html){box.innerHTML=html;box.dataset.html=html;}
  }catch(e){box.textContent='状態を更新できませんでした。'+e.message;delete box.dataset.html;}
  finally{delete box.dataset.busy;}
}
main.addEventListener('click',async event=>{
  const button=event.target.closest('[data-water]');
  if(!button || demoMode)return;
  const box=button.closest('#water-switch');
  if(box.dataset.saving)return;
  const enabled=button.dataset.next==='true';
  if(enabled && !confirm('旧Mizulog親機の電源を切りましたか？ 同時に動かすと記録が混在します。統合親機で水位の受信とAWSへの送信を開始します。'))return;
  box.dataset.saving='1';
  button.disabled=true;
  try{
    await api('/v1/gateways/'+encodeURIComponent(button.dataset.water)+'/mizulog','PUT',
      {enabled,revision:Number(button.dataset.rev)});
    box.textContent='保存しました。親機の報告を確認中…';
  }catch(e){box.textContent='設定を保存できませんでした。'+e.message;}
  finally{delete box.dataset.saving;delete box.dataset.html;void pollWater();}
});
setInterval(()=>{if(!document.hidden)void pollWater();},10000);

function settings() {
  if(demoMode)return panel('デモ環境',empty('デモ首輪は閲覧専用です。'));
  const entry=collars[0];
  const target = collars.find(c=>c.device_id===intervalDevice) || collars.find(c=>c.interval?.reported_revision != null) || entry;
  return panel('首輪の送信間隔・GPS測位', target ? `<form id="interval-form" class="panel-body" data-revision="${target.interval?.revision || 0}">${intervalFields(target)}</form>` : empty('登録済みの首輪がありません')) + waterPanel() + panel('ファームウェア更新', `<form id="ota-form" class="panel-body"><button type="button" class="button" data-ota-list>更新状況を再取得</button>
    <p class="sub">首輪は親機から予約を受け取った後、登録済みのWi-Fiに直接接続して更新します。電池電圧が3.75 V以上のときに試行し、接続できない場合は約15分後に再試行します。</p>
    <div class="form-grid"><label>対象端末<select name="device" required></select></label><label>配信版番号<input name="version" type="number" min="0" max="2147483647" required></label></div>
    <div class="form-bottom"><button class="button primary">予約を保存</button><span role="status"></span></div><small>0 を指定すると予約を解除します。</small></form>`);
}

function render() {
  const view=activeView();
  document.title = views[view] + (demoMode ? "（デモ）" : "") + " | Cowlog";
  document.querySelector('#location').textContent=sectionNames[view];
  document.querySelectorAll('nav a').forEach(link=>{
    if(link.dataset.view===(view==='history'?'collars':view))link.setAttribute('aria-current','page');
    else link.removeAttribute('aria-current');
  });
  releaseFarmMap();
  const testLink = view==='overview' && !demoMode
    ? `<a class="button small" href="${rangeTest?'./':'?test=range'}#overview">${rangeTest?'通常表示に戻る':'通信テスト'}</a>` : '';
  main.innerHTML=`<div class="page-heading"><div><h1>${views[view]}</h1></div><div class="heading-actions">${testLink}<a class="button small" href="${(demoMode?'./':'?demo=1')+'#'+(view==='history'?'collars':view)}">${demoMode?'実データに戻る':'7日間のデモを見る'}</a></div></div>`
    +(fault?`<p class="alert-box" role="status">${esc(fault)}</p>`:'')
    +({overview, collars:monitor, devices:devicePage, logs:eventLog, history:historyPage, registry, settings}[view])();
  main.setAttribute('aria-busy',String(updating || (view==='history' && historyLoading)));
  if(view==='overview' || view==='history'){
    mountFarmMap({areas, comparison:view==='history'?trialLegs():null, trialOnly:view==='history' && trialReport && routeLayer==='trial', selectedId:routeCow, rows:view==='history'?historyMapRows():routeRows, cows, history:view==='history', routeVisible:view==='history'||Boolean(routeCow), focusRoute:view==='history'?Boolean(selectedQuarter):fitRoute, inspectActivity:view==='history'&&Boolean(selectedQuarter), hasFix, collarName, selectRoute});
    if(view==='overview')fitRoute=false;
  }
  if(view==='settings'){pollOta();pollWater();}
  draw();
  if(view==='collars')document.querySelector('#filter').addEventListener('input',e=>{
    filter=e.target.value;
    const holder=document.querySelector('#monitor-results');
    holder.innerHTML=monitorRows(monitorList());
  });
}
async function refresh(force=false) {
  if (updating) return;
  const priorRoute=routeCow;
  const priorMeasurement=cows.find(c=>c.id===priorRoute)?.latest_measured_at;
  updating=true;
  document.querySelector('#refresh').disabled=true;
  try {
    const [d,c,a]=await Promise.allSettled([api('/v1/dashboard'),api('/v1/collars'),api('/v1/farm/areas')]);
    if(d.status==='fulfilled'){cows=d.value.cows;notices=d.value.notices||[];}
    if(c.status==='fulfilled'){collars=c.value.collars;archived=c.value.archived||[];}
    if(a.status==='fulfilled')areas=a.value.features;
    const failed=[d,c,a].filter(x=>x.status==='rejected');
    fault=failed.length?`AWSの取得に失敗しました。 ${failed.map(x=>x.reason.message).join(' / ')}`:'';
    if(!failed.length)lastSync=new Date().toISOString();
  } finally {
    updating=false;
    document.querySelector('#refresh').disabled=false;
    document.querySelector('#sync').textContent=demoMode?'デモ · '+referenceDay+' 時点':fault?'同期エラー':`同期 ${time(lastSync)}`;

    const view=activeView();
    if(view==='devices')void loadDevices();
    if(!force && view==='overview' && routeCow && routeCow===priorRoute && routeDay===today() && cows.find(c=>c.id===routeCow)?.latest_measured_at!==priorMeasurement){
      await selectRoute(routeCow,false);
    }else if(force || view==='logs' || view==='overview' || (view==='collars' && document.activeElement?.id!=='filter'))render();
  }
}
async function showHistory() {
  const request=++historySequence;
  rows=[]; trialReport=null; historyBins=[]; historyCandidates=[]; selectedQuarter=''; historyVersion=''; resetRouteCamera(); historyFault=''; historyLoading=Boolean(chosen && day);
  render();
  if(!historyLoading)return;
  try {
    const result=await api(`/v1/cows/${encodeURIComponent(chosen)}/history?date=${encodeURIComponent(day)}&motion=compare`);
    if(request===historySequence){
      rows=result.measurements.slice().sort((a,b)=>a.measured_at.localeCompare(b.measured_at));
      trialReport=result.comparison??null; historyBins=result.quarters||[]; historyCandidates=result.activity_candidates||[]; historyVersion=result.activity_version||'';
    }
  } catch(error) {
    if(request===historySequence)historyFault=error.message;
  } finally {
    if(request===historySequence){historyLoading=false;if(activeView()==='history')render();}
  }
}

function surface(id) {
  const canvas=document.getElementById(id);
  if(!canvas)return;
  const {width:w,height:h}=canvas.getBoundingClientRect();
  if(!w||!h)return;
  const ratio=window.devicePixelRatio||1;
  canvas.width=Math.round(w*ratio);canvas.height=Math.round(h*ratio);
  const ctx=canvas.getContext('2d');ctx.scale(ratio,ratio);
  return {ctx,w,h};
}

function draw() {
  const chart=surface('chart');
  if(chart){
    const {ctx,w,h}=chart;
    const buckets=Array(24).fill(0);
    for(const r of rows){
      const ts=new Date(Date.parse(r.measured_at)+9*3600000);
      if(Number.isFinite(ts.valueOf()))buckets[ts.getUTCHours()]++;
    }
    const step=(w-28)/24, peak=Math.max(...buckets,1);
    ctx.fillStyle=getComputedStyle(document.documentElement).getPropertyValue('--accent').trim();
    buckets.forEach((n,i)=>{if(n)ctx.fillRect(14+i*step,h-29-(h-54)*n/peak,Math.max(2,step-3),(h-54)*n/peak);});
    ctx.fillStyle='#a1b1bf';ctx.font='10px system-ui';
    for(const i of [0,6,12,18,23])ctx.fillText(i+'時',Math.min(w-25,14+i*step),h-9);
    if(!rows.length)ctx.fillText('記録なし',14,22);
    else ctx.fillText('最大 '+peak+'件 / 時間',14,18);
  }
}

function selectCollar(id) {
  analysisId=id;
  if(activeView()==='collars'){loadAnalysis();document.querySelector('#cow-analysis')?.scrollIntoView({block:'start'});}
  else location.hash='collars';
}
main.addEventListener('click',event=>{
  if(event.target.id==='trial-reference'){void loadTrialReference(event.target);return;}
  const inspect=event.target.closest('[data-inspect-device]');
  if(inspect){analysisId=inspect.dataset.inspectDevice;loadAnalysis();document.querySelector('#device-cow')?.focus();return;}
  const tab=event.target.closest('[data-device-tab]');
  if(tab){
    deviceTab=tab.dataset.deviceTab;
    const weekly=period==='week', count=weekly?7:period==='quarter'?96:24;
    const start=Date.parse(analysisDay+'T00:00:00+09:00')-(weekly?6*DAY:0);
    tab.closest('.device-health').outerHTML=deviceTelemetry(analysisRows,start,count,weekly?DAY:DAY/count,deviceTab);
    main.querySelector('[data-device-tab="'+deviceTab+'"]').focus({preventScroll:true});
    return;
  }
  const link=event.target.closest('[data-collar]');
  if(link){event.preventDefault();if(link.dataset.eventDay)analysisDay=link.dataset.eventDay;else if(link.closest('.route-tools'))analysisDay=routeDay;selectCollar(link.dataset.collar);return;}
  if(event.target.id==='analysis-history'){chosen=analysisId;day=analysisDay;location.hash='history';return;}
  const detail=event.target.closest('[data-record]');
  if(detail){
    document.querySelector('#payload').textContent=JSON.stringify(rows[Number(detail.dataset.record)],null,2);
    document.querySelector('#record').showModal();
  }
  if(event.target.id==='download-comparison' && maintenanceReport){
    const url=URL.createObjectURL(new Blob(['\ufeff'+comparisonCSV(maintenanceReport)],{type:'text/csv;charset=utf-8'}));
    const link=document.createElement('a');link.href=url;link.download=`cowlog-${analysisId}-${analysisDay}-comparison.csv`;link.click();
    setTimeout(()=>URL.revokeObjectURL(url),1000);
  }
  if(event.target.id==='csv' && rows.length){
    const keys=['device_id','measured_at','ingested_at','latitude','longitude','gps_accuracy_m','activity_seconds','coverage_seconds','interval_seconds','battery_percent','lora_rssi_dbm','lora_snr_db','satellites','hdop'];
    const field=(v)=>'"'+String(v??'').replaceAll('"','""')+'"';
    const blob=new Blob(['\ufeff'+[keys.join(','),...rows.map(r=>keys.map(k=>field(r[k])).join(','))].join('\r\n')],{type:'text/csv'});
    const url=URL.createObjectURL(blob);
    const a=document.createElement('a');a.href=url;a.download=`cowlog-${chosen}-${day}.csv`;a.click();
    setTimeout(()=>URL.revokeObjectURL(url),1000);
  }
});
main.addEventListener('input',e=>{
  const form=e.target.closest('#interval-form');
  if (!form || e.target.name==='target') return;
  form.dataset.dirty='1';
  updateGpsHint(form);
});
main.addEventListener('change',e=>{
  const interval = e.target.closest('#interval-form');
  if (interval) {
    if (e.target.name === 'target') {
      delete interval.dataset.dirty;
      intervalDevice = e.target.value;
      const entry = collars.find(c=>c.device_id===intervalDevice);
      interval.innerHTML = intervalFields(entry);
      interval.dataset.revision = entry.interval?.revision || 0;
    } else if (e.target.name === 'preset') {
      const custom = e.target.value === 'custom';
      interval.querySelector('[data-custom]').hidden = !custom;
      interval.elements.amount.disabled = !custom;
      interval.elements.amount.required = custom;
      if (custom) interval.elements.amount.focus();
    }
    updateGpsHint(interval);
    interval.querySelector('[role=status]').textContent = '';
    return;
  }
  if(e.target.id==='trial-layer'){routeLayer=e.target.value;render();return;}
  if(e.target.id==='history-quarter'){selectedQuarter=e.target.value;resetRouteCamera();render();return;}
  if(e.target.id==='route-cow')selectRoute(e.target.value);
  if(e.target.id==='route-day' && e.target.value && e.target.validity.valid){routeDay=e.target.value;selectRoute(routeCow);}
  if(e.target.id==='device-cow'){analysisId=e.target.value;loadAnalysis();}
  if(e.target.id==='analysis-day' && e.target.value && e.target.validity.valid){analysisDay=e.target.value;loadAnalysis();}
  if(e.target.id==='analysis-period'){period=e.target.value;render();}
  if(e.target.id==='filter-status'){filterStatus=e.target.value;render();}

});
let selectedOtaDevice = '';
async function pollOta() {
  const form = document.querySelector('#ota-form');
  if (!form || form.dataset.loading || demoMode) return;
  const select = form.elements.device;
  const status = form.querySelector('[role=status]');
  form.dataset.loading = '1';
  try {
    const {devices} = await api('/v1/ota');
    if (!form.isConnected) return;
    const selected = select.value || selectedOtaDevice;
    select.replaceChildren(...devices.map(d => {
      const state = !d.desired || d.desired < d.reported ? '予約なし' : d.desired === d.reported ? '更新完了' : '版 '+d.desired+' を予約中';
      const number = collars.find(c=>c.device_id===d.id)?.number;
      return new Option((number?number+' · ':'')+d.id+'　現在 '+(d.reported ?? '未報告')+' ／ '+state, d.id);
    }));
    if (devices.some(d=>d.id===selected)) select.value = selected;
    if (!devices.length) status.textContent = 'OTA対応端末が登録されていません';
  } catch (error) { status.textContent = error.message; }
  finally { delete form.dataset.loading; }
}
main.addEventListener('change', e => {
  if (e.target.matches('#ota-form [name=device]')) {
    selectedOtaDevice = e.target.value;
    e.target.form.elements.version.value = '';
    e.target.form.querySelector('[role=status]').textContent = '';
  }
});
main.addEventListener('click', e => {
  if (e.target.closest('[data-ota-list]')) pollOta();
});
main.addEventListener('submit',async e=>{
  e.preventDefault();
  const form=e.target, data=Object.fromEntries(new FormData(form));
  if (form.id === 'ota-form') {
    const status = form.querySelector('[role=status]');
    try {
      await api('/v1/ota/'+encodeURIComponent(data.device),'PUT',{version:Number(data.version)});
      status.textContent = '保存しました';
      form.querySelector('[data-ota-list]').click();
    } catch (error) { status.textContent = error.message; }
    return;
  }
  if (form.id === 'interval-form') {
    if (form.dataset.saving) return;
    const value = data.preset === 'custom' ? Number(data.amount) * Number(data.unit) : Number(data.preset);
    const seconds = Math.round(value);
    const message = form.querySelector('[role=status]');
    if (!Number.isFinite(value) || seconds < 15 || seconds > 3600 || Math.abs(value-seconds)>1e-8) {
      message.textContent = '15秒〜60分の範囲で、秒に換算して整数になる値を入力してください。';
      return;
    }
    form.dataset.saving = '1';
    const controls = [...form.elements].filter(el=>!el.disabled);
    controls.forEach(el=>el.disabled=true);
    try {
      const status = await api('/v1/collars/'+encodeURIComponent(data.target)+'/interval','PUT',
        {seconds,expected_revision:Number(form.dataset.revision),...(data.gps!==undefined?{gps_wait_seconds:Number(data.gps)}:{})});
      delete form.dataset.dirty;
      collars.find(c=>c.device_id===data.target).interval = status;
      form.dataset.revision = status.revision;
      form.querySelector('[data-interval-status]').innerHTML = intervalSummary(status);
      message.textContent = status.reported_revision === status.revision && status.reported === status.desired ? '首輪で確認済みです' : '親機との次の通常通信で首輪に渡します';
    } catch(error) { message.textContent = error.message; }
    finally { controls.forEach(el=>el.disabled=false); delete form.dataset.saving; }
    return;
  }
  if(form.id==='history-form'){chosen=analysisId=data.collar;day=analysisDay=data.day;await showHistory();return;}
});
window.addEventListener('hashchange',()=>{
  registryFeedback='';
  if(registryDialog.open)registryDialog.close();
  window.scrollTo(0,0);
  if(activeView()==='devices')void loadDevices();
  if(rangeTest && activeView()==='overview')updateRange();
  if(activeView()==='history')showHistory();
  else if(['devices','collars'].includes(activeView()) && cows.length){analysisId ||= cows[0].id;loadAnalysis();}
  else render();
});
window.addEventListener('resize',draw);
document.querySelector('#refresh').addEventListener('click',async()=>{
  await Promise.all([refresh(true),updateRange()]);
  if(activeView()==='overview' && routeCow)await selectRoute(routeCow,false);
  if(['devices','collars'].includes(activeView()) && analysisId)await loadAnalysis();
  if(activeView()==='history')await showHistory();
});
setInterval(pollIntervals,10000);
setInterval(()=>{if(document.querySelector('[data-debug="stop"]'))void pollIntervals();},2500);
setInterval(pollOta,15000);
setInterval(()=>{if(!document.hidden && ['overview','logs','devices'].includes(activeView()))refresh();},30000);
if (rangeTest) {
  render();
  updateRange();
  setInterval(updateRange,3000);
  document.addEventListener('visibilitychange',updateRange);
}
await refresh(true);
if(activeView()==='history')await showHistory();

if(['devices','collars'].includes(activeView()) && cows.length){analysisId=cows[0].id;await loadAnalysis();}
