// A base loop and three policies, all using the same keys and endpoint.
import { base, field, interrupt, localRequest, mailbox, signals } from './runtime.mjs'

if (!process.stdin.isTTY) throw new Error('Use an interactive terminal')
const server = Bun.serve({
  hostname: '127.0.0.1', port: 0,
  async fetch() {
    await Bun.sleep(2500)
    return new Response('example response')
  },
})
const request = localRequest(server.port)
const apps = [base, mailbox, interrupt, signals].map(start => start(request, {wake: draw}))
const labels = ['Base ', 'OTP  ', 'RTIC ', 'Solid']
let painted = false
function summary(ui) {
  const data = field(ui, 'data')
  let status = data.label
  if (status === 'Complete') {
    status = data.value.label === 'Ok' ? `HTTP ${field(data.value.value, 'status').value}` : 'Fetch failed'
  }
  return `line ${field(ui, 'line').value}    ticks ${field(ui, 'ticks').value}    ${status}`
}
function draw() {
  const rows = apps.map((app, i) => `\r\x1b[2K${labels[i]}    ${summary(app.drain())}`)
  process.stdout.write((painted ? `\x1b[${rows.length - 1}A` : '') + rows.join('\n'))
  painted = true
}

function input(key) {
  for (const app of apps) app.key(key)
  draw()
}

console.log('j move · c cancel fetch · r reload · p defer OTP fetch · v hide data · q quit')
const raw = process.stdin.isRaw
try {
  process.stdin.setRawMode(true)
  input('r')
  outer: for await (const chunk of process.stdin) {
    for (const key of chunk.toString()) {
      if (['q', '\x03', '\x04'].includes(key)) break outer
      if ('jcrpv'.includes(key)) input(key)
    }
  }
} finally {
  process.stdin.setRawMode(raw)
  for (const app of apps) app.close()
  server.stop(true)
  console.log()
}
