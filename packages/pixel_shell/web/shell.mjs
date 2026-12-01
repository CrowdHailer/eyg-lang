import 'core-js/actual/string/replace-all';
import 'unicode-segmenter/intl-polyfill';
import {Terminal} from '@xterm/xterm';
import {FitAddon} from '@xterm/addon-fit';
import * as tui from '../build/dev/javascript/pixel_shell/pixel_shell.mjs';
import {complete} from '../build/dev/javascript/pixel_shell/hub.mjs';

const term = new Terminal({fontSize:13,scrollback:0,disableStdin:true,theme:{background:'#11151c'},screenReaderMode:true});
const fit = new FitAddon();term.loadAddon(fit);
term.open(document.getElementById('terminal'));
term.write('\x1b[?2004h\x1b[?25l');
let state=tui.init(), inflight=null;
function draw(){
  term.write(tui.frame(state,term.cols,term.rows));
  const req=tui.pending(state);
  if(req instanceof tui.Idle || inflight?.id===req.id)return;
  if(req instanceof tui.Invalid || inflight){
    state=tui.reply(state,req.id,req.label,JSON.stringify({error:req.message || 'Android request still pending'}));
    draw();return;
  }
  inflight=req;
  try{Android.request(req.label,JSON.stringify(req.argument))}
  catch{window.eygReply({error:'Android service unavailable'})}
}
window.eygReply=result=>{
  if(!inflight)return;
  const {id,label}=inflight;inflight=null;
  state=tui.reply(state,id,label,JSON.stringify(result));draw();
  if((label==='WifiConnect' || label==='WifiScan') && typeof result.ok==='string'){state=tui.refresh(state);draw()}
};
window.eygHubReply=(id,status,text)=>{state=complete(id,status,text,state);draw()};
window.eygOnline=()=>{state=tui.refresh(state);draw()};
function input(data){state=tui.terminal_input(state,data);if(state.quit){if(!inflight)state=tui.init();}draw()}
// Android WebView 74 reports both key events and IME text edits for printable
// keys. Use only committed DOM text for those keys; never send both to ETUI.
const ime=document.getElementById('ime'), anchor='\u200b';
function reset(){ime.value=anchor;ime.setSelectionRange(1,1)}
reset();
const focus=()=>ime.focus({preventScroll:true});
document.getElementById('terminal').addEventListener('click',e=>{
  const r=document.querySelector('.xterm-screen').getBoundingClientRect();
  const x=Math.floor((e.clientX-r.left)*term.cols/r.width), y=Math.floor((e.clientY-r.top)*term.rows/r.height);
  state=tui.tap(state,term.cols,term.rows,x,y);focus();draw();
});
function commit(){
  const value=ime.value;reset();
  if(!value)input('\x7f'); else {const text=value.replace(/^\u200b/,'');if(text)input(text.replace(/\n/g,'\r'))}
}
let composing=false;
ime.oncompositionstart=()=>{composing=true};
ime.oncompositionend=()=>{composing=false;commit()};
ime.oninput=e=>{if(!composing && !e.isComposing)commit()};
ime.onkeydown=e=>{
  if(e.isComposing || e.keyCode===229)return;
  const keys={Enter:'\r',Escape:'\x1b',Tab:'\t',ArrowUp:'\x1b[A',ArrowDown:'\x1b[B',ArrowLeft:'\x1b[D',ArrowRight:'\x1b[C',Backspace:'\x7f'};
  const seq=keys[e.key] || (e.ctrlKey && /^[a-z]$/i.test(e.key) && e.key!=='v' ? String.fromCharCode(e.key.toUpperCase().charCodeAt(0)-64) : null);
  if(seq){e.preventDefault();input(seq)}
  else if(!e.altKey && !e.ctrlKey && !e.metaKey && [...e.key].length===1){e.preventDefault();input(e.key)}
};
ime.onpaste=e=>{e.preventDefault();input('\x1b[200~'+e.clipboardData.getData('text/plain')+'\x1b[201~');reset()};
function resize(){fit.fit();draw()}
window.addEventListener('resize',resize);resize();
if(window.Android){state=tui.refresh(state);draw()}
