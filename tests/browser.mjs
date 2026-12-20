import {spawn} from 'node:child_process'
import fs from 'node:fs'
import assert from 'node:assert/strict'
import path from 'node:path'
import {tmpdir} from 'node:os'
import {pathToFileURL} from 'node:url'
const profile=fs.mkdtempSync(path.join(tmpdir(),'chatscan-readme-'))
const p=spawn('chromium',['--headless','--disable-gpu','--no-first-run','--disable-background-networking','--remote-debugging-pipe','--user-data-dir='+profile,'about:blank'],{stdio:['ignore','ignore','ignore','pipe','pipe']})
let id=0,buf='',loaded
const callbacks=new Map()
p.stdio[4].setEncoding('utf8').on('data',data=>{
 buf+=data
 while(buf.includes('\0')){
 const j=buf.indexOf('\0'),msg=JSON.parse(buf.slice(0,j))
 buf=buf.slice(j+1)
 if(msg.method==='Page.loadEventFired') loaded?.()
 if(msg.method==='Runtime.exceptionThrown')console.error(msg.params.exceptionDetails.exception?.description)
 if(msg.method==='Runtime.consoleAPICalled' && msg.params.type==='error') console.error(msg.params.args.map(x=>x.description||x.value))
 if(callbacks.has(msg.id)){callbacks.get(msg.id)(msg);callbacks.delete(msg.id)}
 }
})
const send=(method,params={},sessionId)=>new Promise((resolve,reject)=>{
 const current=++id
 callbacks.set(current,m=>m.error?reject(Error(m.error.message)):resolve(m.result))
 p.stdio[3].write(JSON.stringify({id:current,method,params,sessionId})+'\0')
})
try{
 const {targetId}=await send('Target.createTarget',{url:'about:blank'})
 const {sessionId}=await send('Target.attachToTarget',{targetId,flatten:true})
 const dom=(m,a)=>send(m,a,sessionId)
 const js=async expression=>{
 const r=await dom('Runtime.evaluate',{expression,returnByValue:true,awaitPromise:true})
 if(r.exceptionDetails)throw Error(r.exceptionDetails.exception?.description||r.exceptionDetails.text)
 return r.result.value
 }
 await dom('Page.enable')
 await dom('Runtime.enable')
 const base=process.argv[2] || pathToFileURL(path.resolve('zig-out/pages/README.html')).href
 for (const [width,height,mode] of [[1360,960,'live'],[390,844,'live'],[320,720,'fallback'],[375,800,'noscript']]){
  await dom('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:width<500})
  await dom('Emulation.setTouchEmulationEnabled',{enabled:width<500})
  if(mode==='fallback')await dom('Page.addScriptToEvaluateOnNewDocument',{source:'window.WebAssembly=undefined'})
  if(mode==='noscript')await dom('Emulation.setScriptExecutionDisabled',{value:true})
  const url=base+'?view='+width
  const complete=new Promise(resolve=>{loaded=resolve})
  const nav=await dom('Page.navigate',{url})
  assert.ok(!nav.errorText,nav.errorText)
  await complete
  if(mode==='noscript')await dom('Emulation.setScriptExecutionDisabled',{value:false})
  assert.equal(await js('location.href'),url)
  await js('window.runtime')
  console.log(width,await js('[document.title,document.querySelector("#state")?.textContent, document.activeElement.tagName,scrollY,innerWidth,document.documentElement.scrollWidth, matchMedia("(pointer:fine)").matches]'))
  assert.equal(await js('JSON.parse(document.querySelector("#frontmatter").textContent).schema'),1)
  assert.ok(await js('document.querySelector("#context .hit").textContent.includes("one idempotency")'))
  assert.ok(await js('document.documentElement.scrollWidth<=innerWidth'))
  assert.equal(await js('getComputedStyle(document.querySelector("summary")).cursor'),'pointer')
  fs.writeFileSync('zig-out/preview-'+width+'.png',Buffer.from((await dom('Page.captureScreenshot')).data,'base64'))
  if (mode!=='live') {
   assert.ok(await js('document.querySelector("#controls").hidden'))
   continue
  }
  assert.ok(await js('!!document.querySelector("#tty canvas")'))
  assert.equal(await js('q("#tty").contains(document.activeElement)'),width>820)
  assert.ok(await js('!localStorage.length && !sessionStorage.length'))
  assert.equal(await js('document.querySelector("[data-query=retry]").click();q("#position").textContent'),'1 / 2')
  assert.equal(await js('q("#next").click();q("#position").textContent'),'2 / 2')
  assert.equal(await js('q("#more").click();q("#context").children.length'),7)
  assert.equal(await js('q("#words").value="nonesuch";q("form").requestSubmit();q("#position").textContent'),'0 matches')
  assert.equal(await js('q("#reset").click();q("#location").textContent'),'rollout-orbit.jsonl:5')
  if (width<820) {
   const point=await js('q("#tty canvas").scrollIntoView({block:"center"}); const box=q("#tty canvas").getBoundingClientRect(); ({x:box.x+15,y:box.y+15})')
   await dom('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[point]})
   await dom('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]})
   assert.ok(await js('q("#tty").contains(document.activeElement)'))
  }
  for (const key of [...'cache','Enter']){
   await dom('Input.dispatchKeyEvent',{type:'keyDown',key,text:key==='Enter'?'\r':key,code:key==='Enter'?'Enter':'Key'+key.toUpperCase()})
   await dom('Input.dispatchKeyEvent',{type:'keyUp',key})
  }
  assert.equal(await js('q("#location").textContent'),'rollout-orbit.jsonl:7')
  assert.equal(await js('q("#reset").click();q("#context").children.length'),3)
  assert.ok(await js('!localStorage.length && !sessionStorage.length'))
  assert.equal(await js('q("nav a").hash'),'#install')
  await js('q("nav a").click()')
  assert.equal(await js('location.hash'),'#install')
  await js('new Promise(resolve=>{onhashchange=()=>resolve(true);history.back()})')
  assert.equal(await js('location.hash'),'')
  await js('new Promise(resolve=>{onhashchange=()=>resolve(true);history.forward()})')
  assert.equal(await js('location.hash'),'#install')
  console.log('Passed',width)
 }
}finally{await send('Browser.close')}
