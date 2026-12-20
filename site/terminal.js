// @big_o {"function":"terminal::connect","id":"prompt_input","n":"input characters (48 max)","work":"terminal cells","model":"O(n)"}
async function connect(host, submit) {
  await GhosttyWeb.init()
  const term = new GhosttyWeb.Terminal({
    cols:28, rows:6, fontSize:15, scrollback:0,
    fontFamily:'"Berkeley Mono", ui-monospace, monospace',
    theme:{background:'#193549',foreground:'#fff',cursor:'#ffc600',yellow:'#ffc600'}
  })
  host.hidden = false
  // ghostty-web 0.4.0 open() calls focus(), which also queues a second focus.
  // Suppress both calls at the source; blurring after open loses the race.
  term.focus = () => {}
  try { term.open(host) } finally { delete term.focus }
  host.style.removeProperty('outline') // Let :focus-within override Ghostty's inline reset.
  // Ghostty can focus its editable host or the keyboard textarea inside it.
  const syncCursor = () => {
    term.options.cursorBlink = document.hasFocus() && host.matches(':focus-within')
  }
  host.addEventListener('focusin',syncCursor)
  host.addEventListener('focusout',syncCursor)
  window.addEventListener('focus',syncCursor)
  window.addEventListener('blur',syncCursor)
  syncCursor()
  const fit = () => term.resize(Math.max(18,Math.floor(host.clientWidth/10)),6)
  fit()
  new ResizeObserver(fit).observe(host)
  let line = ''
  const prompt = '\x1b[33mfind >\x1b[0m '
  const edit = () => term.write('\x1b[4;1H\x1b[J'+prompt+line)
  const show = (query, result) => {
    line = ''
    term.write('\x1b[2J\x1b[H'+prompt+query.slice(0,term.cols-8)+'\r\n'+result)
    edit()
  }
  term.onData(data => {
    if (data.startsWith('\x1b')) return
    if (data === '\r' || data === '\n') return submit(line)
    if (data === '\x7f' || data === '\b') line = line.slice(0,-1)
    else if (data === '\x15') line = ''
    else if (data.length+line.length<=48 && /^[a-z0-9 ]+$/i.test(data)) line += data
    edit()
  })
  host.querySelector('textarea')?.setAttribute('aria-label','Search words, then Enter')
  if (matchMedia('(min-width: 820px) and (not (pointer:coarse))').matches && document.activeElement===document.body && !location.hash) host.focus({preventScroll:true})
  return show
}
