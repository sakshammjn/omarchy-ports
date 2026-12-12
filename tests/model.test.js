// Run with: node --test tests/
const test = require("node:test")
const assert = require("node:assert")
const fs = require("node:fs")
const path = require("node:path")
const vm = require("node:vm")

// Model.js is a QML library; strip the pragma and evaluate it as plain JS.
const src = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8").replace(/^\.pragma.*$/m, "")
const ctx = {}
vm.runInNewContext(src, ctx)
const M = ctx

const row = (o) => Object.assign({
  port: 3000, pid: 10, addresses: ["127.0.0.1"], exposed: false, name: "node",
  cmdline: "node server.js", uid: 1000, start: 5, kind: "node", needsRoot: false, elapsed: 5,
}, o)

test("arrange puts dev servers first, then by port", () => {
  const out = M.arrange([
    row({ port: 22, pid: 1, kind: "", name: "sshd" }),
    row({ port: 8080, pid: 2 }),
    row({ port: 3000, pid: 3 }),
  ])
  assert.deepStrictEqual(out.map(r => r.port), [3000, 8080, 22])
  assert.deepStrictEqual(out.map(r => r.group), ["dev", "dev", "other"])
  assert.strictEqual(out[0].key, "3000:3")
})

test("filter matches every word across fields", () => {
  const rows = M.arrange([
    row({ port: 3000, pid: 3, cmdline: "node vite --port 3000", kind: "vite" }),
    row({ port: 5432, pid: 4, name: "postgres", cmdline: "postgres -D /data", kind: "postgres", addresses: ["0.0.0.0"], exposed: true }),
  ])
  assert.strictEqual(M.filter(rows, "").length, 2)
  assert.strictEqual(M.filter(rows, "VITE").length, 1)
  assert.strictEqual(M.filter(rows, ":5432")[0].name, "postgres")
  assert.strictEqual(M.filter(rows, "exposed")[0].port, 5432)
  assert.strictEqual(M.filter(rows, "post data").length, 1)
  assert.strictEqual(M.filter(rows, "post vite").length, 0)
  assert.strictEqual(M.filter(rows, "   ").length, 2)
})

test("filter does not treat input as a pattern", () => {
  const rows = M.arrange([row()])
  assert.strictEqual(M.filter(rows, ".*").length, 0)
  assert.strictEqual(M.filter(rows, "(").length, 0)
})

test("reselect keeps the process, else the position", () => {
  const rows = M.arrange([row({ port: 1, pid: 1 }), row({ port: 2, pid: 2 }), row({ port: 3, pid: 3 })])
  assert.strictEqual(M.reselect(rows, "3:3", 0), 2)
  assert.strictEqual(M.reselect(rows, "9:9", 1), 1)
  assert.strictEqual(M.reselect(rows, "9:9", 7), 2)
  assert.strictEqual(M.reselect([], "1:1", 3), 0)
  assert.strictEqual(M.reselect(rows, "", 1), 1)
})

test("signature ignores elapsed but sees real changes", () => {
  const a = [row({ elapsed: 1 })]
  const b = [row({ elapsed: 99 })]
  assert.strictEqual(M.signature(a), M.signature(b))
  assert.notStrictEqual(M.signature(a), M.signature([row({ port: 3001 })]))
})

test("formatElapsed", () => {
  const f = { s: "%1s", m: "%1m", h: "%1h %2m", d: "%1d %2h" }
  assert.strictEqual(M.formatElapsed(5, f), "5s")
  assert.strictEqual(M.formatElapsed(125, f), "2m")
  assert.strictEqual(M.formatElapsed(3 * 3600 + 12 * 60, f), "3h 12m")
  assert.strictEqual(M.formatElapsed(2 * 86400 + 4 * 3600, f), "2d 4h")
  assert.strictEqual(M.formatElapsed(-1, f), "")
})

test("bindLabel collapses dual stack", () => {
  assert.strictEqual(M.bindLabel(row({ addresses: ["0.0.0.0", "::"] })), "0.0.0.0 + ::")
  assert.strictEqual(M.bindLabel(row({ addresses: ["127.0.0.1", "::1"] })), "127.0.0.1 + ::1")
  assert.strictEqual(M.bindLabel(row({ addresses: ["192.168.1.5"] })), "192.168.1.5")
})
