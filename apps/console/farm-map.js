import {usableRoutePoint, routeLinked, trackRows} from '/analysis.js';
const tileRoot = 'https://cyberjapandata.gsi.go.jp/xyz';
const farmCenter = [33.5004, 132.6740];
const cameras = new Map();
let followGps=true, lastFocus='';
let activeMap, activeKey, imagery = false;

export function mapPanel(history,controls='',showRoute=history) {
  return `<section class="panel farm-panel"><div class="panel-head"><h2>${history?'移動経路':'牧場マップ'}</h2>
    <div class="map-controls"><div class="layer-switch" role="group" aria-label="地図の種類">
    <button type="button" data-layer="plot">区画図</button><button type="button" data-layer="photo">航空写真</button></div>
    <button type="button" class="button small" data-fit="farm">牧場全体</button>
    ${history?'':'<button type="button" class="button small" data-fit="gps" hidden>子機の位置へ</button>'}
    ${showRoute?'<button type="button" class="button small" data-fit="route">経路に合わせる</button>':''}</div></div>
    ${controls}<div id="farm-map" aria-label="牛の位置と経路の地図"></div><p class="map-position" role="status" hidden></p><p class="map-message" role="status" hidden></p></section>`;
}
export function releaseFarmMap() {
  if (!activeMap) return;
  cameras.set(activeKey, {center:activeMap.getCenter(), zoom:activeMap.getZoom()});
  activeMap.remove();
  activeMap = null;
}
export function resetRouteCamera() {
  if(activeKey==='history') releaseFarmMap();
  cameras.delete('history');
}

export function mountFarmMap({comparison=null, trialOnly=false, areas, rows, cows, selectedId, history, routeVisible, focusRoute, inspectActivity=false, hasFix, collarName, selectRoute}) {
  const accent=getComputedStyle(document.documentElement).getPropertyValue('--accent').trim();
  const key = history ? 'history' : 'overview';
  const map = L.map('farm-map', {center:farmCenter, zoom:16, minZoom:8, maxZoom:21, zoomSnap:0.25, zoomDelta:0.5, preferCanvas:!history});
  activeMap=map; activeKey=key;
  map.attributionControl.setPrefix(false);
  const panel = map.getContainer().closest('.farm-panel');
  const message = panel.querySelector('.map-message');
  const polygons = L.geoJSON(areas, {interactive:false}).addTo(map);
  const farmBounds = polygons.getBounds();
  const routeBounds = L.latLngBounds([]);
  const markerBounds = L.latLngBounds([]);
  // Use the most recently reporting collar even while it is waiting for its first fix.
  const newest=cows.reduce((best,c)=>!best || (Date.parse(c.latest_measured_at)||0)>(Date.parse(best.latest_measured_at)||0)?c:best,null);
  const target=selectedId?cows.find(c=>c.id===selectedId):newest;
  const fix=target?.latest_position;
  const valid=hasFix(fix) && Math.abs(fix.latitude)<=90 && Math.abs(fix.longitude)<=180 && (fix.latitude!==0 || fix.longitude!==0) && Number.isFinite(Date.parse(fix.measured_at));
  const positionNote=panel.querySelector('.map-position');
  const gpsButton=panel.querySelector('[data-fit="gps"]');
  function centerGps(force){
    if(history || !imagery || !valid || !followGps)return;
    const signature=[target.id,fix.measured_at,fix.latitude,fix.longitude].join('|');
    if(force || signature!==lastFocus){
      map.setView([fix.latitude,fix.longitude],force || !lastFocus?17:map.getZoom(),{animate:false});
      lastFocus=signature;
    }
  }
  map.on('dragstart',()=>{if(!history)followGps=false;});
  const photo = L.tileLayer(tileRoot+'/seamlessphoto/{z}/{x}/{y}.jpg', {
    maxNativeZoom:18, maxZoom:21, attribution:'<a href="https://maps.gsi.go.jp/development/ichiran.html">出典：国土地理院</a>'
  });
  photo.on('tileerror', ({tile,coords})=>{
    if(!map.hasLayer(photo))return;
    if(!tile.dataset.fallback){
      tile.dataset.fallback='1';
      tile.src=tileRoot+'/nendophoto2018/'+coords.z+'/'+coords.x+'/'+coords.y+'.png';
    } else {
      message.textContent='一部の航空写真を読み込めませんでした。';
      message.hidden=false;
    }
  });
  function changeLayer(next) {
    imagery=next;
    if(next)photo.addTo(map);
    else photo.remove();
    message.hidden=true;
    if(gpsButton){
      gpsButton.hidden=!next;gpsButton.disabled=!valid;
      positionNote.hidden=!next;
      const label=target?collarName(target)+' · ':'';
      const when=valid?new Date(fix.measured_at).toLocaleString('ja-JP',{timeZone:'Asia/Tokyo',hour12:false}):'';
      positionNote.textContent=valid?label+'最終測位 '+when+' JST':label+'子機のGPS測位待ち';
    }
    polygons.setStyle({color:next?'#fff':'#74acb6', weight:next?2.5:1.5,
      fillColor:'#609ba5', fillOpacity:next?0.03:0.16});
    panel.querySelectorAll('[data-layer]').forEach(button=>{
      button.setAttribute('aria-pressed', String((button.dataset.layer==='photo')===next));
    });
  }
  panel.querySelectorAll('[data-layer]').forEach(button=>{
    button.onclick=()=>{
      changeLayer(button.dataset.layer==='photo');
      if(imagery && history && routeBounds.isValid())fit(routeBounds);
      if(!history){followGps=true;if(imagery)centerGps(true);else if(farmBounds.isValid())fit(farmBounds);}
    };
  });
  changeLayer(imagery);
  if(routeVisible){
    let segment=[], prior, first, last;
    function flush() {
      if(segment.length>1)L.polyline(segment,{color:accent,weight:3,opacity:comparison?.length ? .55:1,interactive:false}).addTo(map);
      segment=[];
    }
    for(const row of trialOnly ? [] : trackRows(rows)){
      if(!hasFix(row)||!usableRoutePoint(row)){flush();prior=null;continue;}
      if(inspectActivity && row.activity_state==='unknown')flush();
      if(prior && !routeLinked(prior,row))flush();
      first??=row;last=row;
      const point=[row.latitude,row.longitude];
      routeBounds.extend(point);segment.push(point);prior=row;
      const state=inspectActivity?row.activity_state:null;
      const pointColor=state==='staying'?'#5fcbb3':state==='unknown'?'#89949d':accent;
      const dot=L.circleMarker(point,{radius:comparison?.length?2:state?4:3,weight:1,color:'#fff',fillColor:pointColor,fillOpacity:1,interactive:Boolean(state)}).addTo(map);
      if(state){
        dot.bindTooltip(new Date(row.measured_at).toLocaleTimeString('ja-JP',{timeZone:'Asia/Tokyo'})+' · '+({staying:'滞在',moving:'移動',unknown:'判定不能'}[state]||'判定不能'));
        if(state==='unknown')flush();
      }
    }
    flush();
    if(comparison?.length){
      const legs=comparison.map(([,lat,lon,y,x])=>[[lat,lon],[y,x]]);
      const layer=L.polyline(legs,{color:'#60d4b5',weight:4,opacity:.96,interactive:false}).addTo(map);
      routeBounds.extend(layer.getBounds());
    }
    function endpoint(row,label,direction,color){
      const stamp=new Date(row.measured_at).toLocaleTimeString('ja-JP',{timeZone:'Asia/Tokyo',hour:'2-digit',minute:'2-digit'});
      L.circleMarker([row.latitude,row.longitude],{radius:6,weight:2,color:'#fff',fillColor:color,fillOpacity:1})
        .addTo(map).bindTooltip(label+' '+stamp,{permanent:true,direction,offset:[0,direction==='top'?-6:6]});
    }
    if(first && first===last)endpoint(first,'測位','top',accent);
    else if(first){endpoint(first,'始点','bottom','#258075');endpoint(last,'終点','top',accent);}
  } else {
    polygons.eachLayer(layer=>{
      const label=document.createElement('span');
      label.textContent=layer.feature.properties?.id??'';
      layer.bindTooltip(label,{permanent:true,direction:'center',className:'area-id'});
    });
    for(const cow of cows){
      const m=cow.latest_position;
      if(!hasFix(m))continue;
      const point=[m.latitude,m.longitude];markerBounds.extend(point);
      const label=document.createElement('span'); label.textContent=collarName(cow);
      L.circleMarker(point,{radius:6,weight:2,color:'#fff',fillOpacity:1,
        fillColor:Date.now()-Date.parse(m.measured_at)>900000?'#a69da5':accent})
        .bindTooltip(label,{permanent:true,direction:'right',offset:[7,0]})
        .on('click',()=>selectRoute(cow.id)).addTo(map);
    }
  }
  if(!history && routeVisible && valid){
    const label=document.createElement('span');label.textContent=collarName(target)+' · 最終測位';
    const marker=L.circleMarker([fix.latitude,fix.longitude],{color:'#fff',weight:2,radius:6,fillColor:accent,fillOpacity:1})
      .bindTooltip(label,{permanent:true,direction:'right'});
    if(imagery)marker.addTo(map);
    map.on('layeradd layerremove',event=>{
      if(event.layer===photo){if(map.hasLayer(photo))marker.addTo(map);else marker.remove();}
    });
  }
  function fit(bounds){
    if(bounds.isValid())map.fitBounds(bounds,{padding:[28,30],maxZoom:18,animate:false});
    else map.setView(farmCenter,16);
  }
  const overviewBounds=L.latLngBounds([]).extend(farmBounds).extend(markerBounds).extend(routeBounds);
  const saved=cameras.get(key);
  if(focusRoute && routeBounds.isValid())fit(routeBounds);
  else if(history && imagery && routeBounds.isValid() && !saved)fit(routeBounds);
  else if(saved)map.setView(saved.center,saved.zoom);
  else fit(overviewBounds);
  if(focusRoute && !history)followGps=true;
  centerGps(focusRoute);
  if(gpsButton)gpsButton.onclick=()=>{followGps=true;centerGps(true);};
  panel.querySelector('[data-fit="farm"]').onclick=()=>{followGps=false;fit(farmBounds.isValid()?farmBounds:overviewBounds);};
  const routeButton=panel.querySelector('[data-fit="route"]');
  if(routeButton){routeButton.disabled=!routeBounds.isValid();routeButton.onclick=()=>{followGps=false;fit(routeBounds);};}
}
