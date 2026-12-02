const {spawn}=require("node:child_process");
const fs=require("node:fs");
const os=require("node:os");
const path=require("node:path");
const collect=require("./extract.js");
const dir=fs.mkdtempSync(path.join(os.tmpdir(),"cine-music-browser-smoke-"));
const chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const delay=ms=>new Promise(r=>setTimeout(r,ms));
let processChrome, ws;
(async()=>{
  processChrome=spawn(chrome,["--headless=new","--user-data-dir="+dir,"--remote-debugging-port=0","about:blank"],{stdio:"ignore"});
  let port;
  for(let n=0;n<40;n++){try{port=fs.readFileSync(path.join(dir,"DevToolsActivePort"),"utf8").split("\n")[0];break;}catch{}await delay(250);}
  if(!port)throw Error("Browser did not start");
  const targets=await (await fetch("http://127.0.0.1:"+port+"/json/list")).json();
  const target=targets.find(t=>t.type==="page");
  if(!target)throw Error("No test page");
  ws=new WebSocket(target.webSocketDebuggerUrl);
  const pending=new Map();let seq=0;
  ws.addEventListener("message",e=>{try{const m=JSON.parse(e.data);if(m.id&&pending.has(m.id)){pending.get(m.id)(m);pending.delete(m.id);}}catch{}});
  await new Promise((resolve,reject)=>{ws.addEventListener("open",resolve,{once:true});ws.addEventListener("error",reject,{once:true});});
  const call=(method,params={})=>new Promise(resolve=>{const id=++seq;pending.set(id,resolve);ws.send(JSON.stringify({id,method,params}));});
  await call("Page.navigate",{url:"https://music.youtube.com/"});
  let result, rejected=false;
  for(let n=0;n<18;n++){
    await delay(800);
    const r=await call("Runtime.evaluate",{expression:`(() => {const e=[...document.querySelectorAll("ytmusic-browse-response,ytmusic-section-list-renderer,ytmusic-carousel-shelf-renderer,ytmusic-two-row-item-renderer,ytmusic-responsive-list-item-renderer")]; return {musicOrigin:location.origin==="https://music.youtube.com",consentOrigin:location.hostname==="consent.youtube.com"||location.hostname==="consent.google.com",renderers:e.length,data:e.filter(x=>x.data||x.__data?.data).length};})()`,returnByValue:true});
    result=r.result?.result?.value;
    if(result?.data>0)break;
    if(result?.consentOrigin&&!rejected){
      const choice=await call("Runtime.evaluate",{expression:`(() => {const button=[...document.querySelectorAll("button,input[type=submit]")].find(x=>/^(reject all|rejeitar tudo|rejeitar todos|tout refuser|отклонить все|отказаться от всех)$/i.test((x.innerText||x.value||"").trim()));if(!button)return false;button.click();return true;})()`,returnByValue:true});
      rejected=choice.result?.result?.value===true;
    }
  }
  console.log("Public browser renderer smoke:",JSON.stringify(result??{}));
  if(result?.data>0){
    const r=await call("Runtime.evaluate",{expression:"("+collect.toString()+")('home',null,'https://music.youtube.com/')",returnByValue:true});
    const v=r.result?.result?.value;
    console.log("Actual page parser:",JSON.stringify({ready:v?.ready,loginRequired:v?.loginRequired,shelves:v?.shelves?.length,items:v?.items?.length}));
  }else console.log("Browser smoke inconclusive: no music renderers in a fresh anonymous browser.");
})().catch(e=>{console.log("Browser smoke unavailable:",e.message)}).finally(()=>{ws?.close();processChrome?.kill();setTimeout(()=>{try{fs.rmSync(dir,{recursive:true,force:true});}catch{}},500);});
