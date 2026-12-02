"use strict";
const input = document.getElementById("link");
const sync = document.getElementById("sync");
const progress = document.getElementById("progress");
const status = document.getElementById("status");
try { if (location.hash) input.value = decodeURIComponent(location.hash.slice(1)); } catch {}
history.replaceState(null,"",location.pathname);

const sleep = ms => new Promise(resolve=>setTimeout(resolve,ms));
function pairingURL(value) {
  const url = new URL(value.trim());
  const a = url.hostname.split(".").map(Number);
  const privateIP = a.length===4 && a.every(x=>Number.isInteger(x)&&x>=0&&x<=255) &&
    (a[0]===10 || a[0]===172&&a[1]>=16&&a[1]<=31 || a[0]===192&&a[1]===168 || a[0]===169&&a[1]===254);
  if (url.protocol!=="http:" || !privateIP || !url.port || url.username || url.password ||
      url.pathname!=="/" || url.search || !/^#[0-9a-f]{32}$/i.test(url.hash)) throw Error("Нужна одноразовая локальная ссылка с экрана CINÉ.");
  return url;
}
function unique(items) {
  const seen = new Set();
  return items.filter(x=>x && !seen.has(x.kind+":"+x.id) && seen.add(x.kind+":"+x.id));
}
async function scan(tabID, url, mode, scroll) {
  await chrome.tabs.update(tabID,{url});
  let last = {items:[],shelves:[]}, all = [], home = [], stable=0;
  let loaded = false;
  for(let n=0;n<40;n++) {
    await sleep(350);
    const tab = await chrome.tabs.get(tabID);
    if(tab.status==="complete") { loaded=true; break; }
  }
  if(!loaded) throw Error("YouTube Music не загрузился.");
  for(let n=0;n<(scroll?18:12);n++) {
    try {
      const [response] = await chrome.scripting.executeScript({target:{tabId:tabID},world:"MAIN",func:collectMusicPage,args:[mode,null,url]});
      last = response.result || last;
      if(last.loginRequired) throw Error("Сначала войди на music.youtube.com в этом браузере.");
      if(!last.ready) { await sleep(500); continue; }
      const prior=all.length;
      all = unique([...all,...last.items]);
      const seen = new Set(home.map(x=>x.title+"|"+x.items.slice(0,3).map(y=>y.id).join(",")));
      home.push(...last.shelves.filter(x=>{const key=x.title+"|"+x.items.slice(0,3).map(y=>y.id).join(",");return !seen.has(key)&&seen.add(key);}));
      if (all.length && all.length===prior) stable++; else stable=0;
      if (all.length && (!scroll || stable>=2)) break;
      if(scroll && all.length) {
        await chrome.scripting.executeScript({target:{tabId:tabID},world:"MAIN",func:()=>{
          const nodes=[...document.querySelectorAll("ytmusic-responsive-list-item-renderer, ytmusic-two-row-item-renderer")].filter(x=>x.getClientRects().length&&!x.closest("[hidden],ytmusic-player-page"));
          nodes.at(-1)?.scrollIntoView({block:"end"});
        }});
      }
    } catch (e) {
      if(e.message.startsWith("Сначала")) throw e;
      const tab=await chrome.tabs.get(tabID);
      if(tab.url && !tab.url.startsWith("https://music.youtube.com/")) throw Error("Сначала войди на music.youtube.com в этом браузере.");
    }
    await sleep(scroll?700:450);
  }
  return {items:all,shelves:home.slice(0,100),ready:last.ready===true};
}
async function send(url,payload) {
  const raw = Uint8Array.from(url.hash.slice(1).match(/../g),x=>parseInt(x,16));
  const key = await crypto.subtle.importKey("raw",raw,{name:"AES-GCM"},false,["encrypt"]);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const plain = new TextEncoder().encode(JSON.stringify(payload));
  if(plain.length>8*1024*1024) throw Error("Библиотека слишком большая для одного импорта.");
  const sealed = new Uint8Array(await crypto.subtle.encrypt({name:"AES-GCM",iv,additionalData:new TextEncoder().encode("CINE-MUSIC-IMPORT-v1")},key,plain));
  const data = new Uint8Array(iv.length+sealed.length);data.set(iv);data.set(sealed,iv.length);
  const response = await fetch(url.origin+"/import",{method:"POST",body:data,headers:{"Content-Type":"application/octet-stream"},credentials:"omit",cache:"no-store"});
  if(!response.ok) throw Error("Apple TV отклонил импорт. Проверь, что экран подключения открыт, и повтори с новой ссылкой.");
}
sync.addEventListener("click",async()=>{
  let url, tab;
  try {
    url=pairingURL(input.value);
    const permission=await chrome.permissions.request({origins:["http://"+url.hostname+"/*"]});
    if(!permission) throw Error("Нужно разрешить передачу данных на этот Apple TV.");
    sync.disabled=true;progress.hidden=false;progress.value=0;
    status.textContent="Открываю музыкальные страницы…";
    tab=await chrome.tabs.create({url:"https://music.youtube.com/",active:false});
    const payload={version:1,home:[],likes:[],albums:[],playlists:[],history:[],playlistTracks:{},completedPages:[]};
    const pages=[
      ["likes","https://music.youtube.com/playlist?list=LM",["song","video"],"Любимые треки"],
      ["albums","https://music.youtube.com/library/albums",["album","single"],"Сохранённые альбомы"],
      ["playlists","https://music.youtube.com/library/playlists",["playlist"],"Музыкальные плейлисты"],
      ["history","https://music.youtube.com/history",["song","video"],"История прослушивания"],
      ["home","https://music.youtube.com/",null,"Персональная главная"]
    ];
    for(let i=0;i<pages.length;i++){
      const [name,page,kinds,label]=pages[i];
      status.textContent=label+"…";
      const result=await scan(tab.id,page,name,name!=="home");
      if(name==="home") payload.home=result.shelves.filter(s=>s.items.length).slice(0,80);
      else payload[name]=unique(result.items.filter(x=>kinds.includes(x.kind))).slice(0,name==="playlists"?500:5000);
      if(result.ready && (name==="home"?payload.home.length:payload[name].length)) payload.completedPages.push(name);
      progress.value=(i+1)/10;
    }
    if(!payload.likes.length&&!payload.albums.length&&!payload.playlists.length&&!payload.history.length)
      throw Error("Личная библиотека не обнаружена. Проверь вход в YouTube Music; пустая или анонимная лента не будет импортирована.");
    const deadline=Date.now()+5*60*1000;
    const playlists=unique([...payload.playlists,...payload.home.flatMap(s=>s.items).filter(x=>x.kind==="playlist")]).filter(x=>x.id!=="LM").slice(0,30);
    for(let i=0;i<playlists.length;i++){
      const item=playlists[i];
      status.textContent="Треки плейлистов: "+(i+1)+" / "+playlists.length;
      const result=await scan(tab.id,"https://music.youtube.com/playlist?list="+encodeURIComponent(item.id),"playlist",true);
      const tracks=unique(result.items.filter(x=>["song","video"].includes(x.kind))).slice(0,5000);
      if(tracks.length) payload.playlistTracks[item.id]=tracks;
      progress.value=0.5+0.45*(i+1)/Math.max(1,playlists.length);
      // Keep time and size bounded; an incomplete collection is not labelled complete.
      if(Date.now()>deadline || JSON.stringify(payload).length>5*1024*1024) break;
    }
    status.textContent="Передаю библиотеку на Apple TV…";
    await send(url,payload);
    progress.value=1;input.value="";
    status.textContent="Готово: "+payload.likes.length+" любимых треков, "+payload.albums.length+" альбомов, "+payload.playlists.length+" плейлистов, "+payload.home.length+" полок главной. Открой Музыку в CINÉ.";
  }catch(e){status.textContent=e.message||"Не удалось синхронизировать.";progress.hidden=true;}
  finally{
    if(tab) await chrome.tabs.remove(tab.id).catch(()=>{});
    if(url) await chrome.permissions.remove({origins:["http://"+url.hostname+"/*"]}).catch(()=>{});
    sync.disabled=false;
  }
});
