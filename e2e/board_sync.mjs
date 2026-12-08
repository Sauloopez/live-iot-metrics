// Data extraction over USB (/devices/sync) against the REAL board, not a simulated node.
//
// Playwright can not pick a serial port in Chrome's chooser, so navigator.serial is replaced by
// a bridge: Node opens the board's port (/dev/ttyUSB0) and the page reads and writes its bytes
// through exposed functions. Everything else is real: firmware, serial protocol, browser code,
// LiveView and database.
//
// The test first sets the node clock and adds an analog sensor (floating pin, fast interval) so
// the node records measurements while it waits; then it extracts them with the browser and
// checks that the node released all of them. At the end the test sensor is removed.
//
// Needs the board connected with the `coap` or `isolated` firmware, the database and the
// server running. Not part of run_all.mjs.
// Usage: node board_sync.mjs [seconds of measuring, default 60]
//   BOARD_PORT  serial device (default /dev/ttyUSB0)
import { execSync, spawnSync } from "node:child_process";
import { openSync } from "node:fs";
import tty from "node:tty";
import { toCli } from "../assets/js/serial/cli.js";
import {
  checker,
  gotoLive,
  launch,
  ROOT_DIR,
  shot,
  waitForLiveView,
} from "./support.mjs";

const SECONDS = Number(process.argv[2] || 60);
const DEVICE = process.env.BOARD_PORT || "/dev/ttyUSB0";
const SENSOR_ID = 90; // test sensor, removed at the end
const INTERVAL_MS = 250;

// Deletes the readings of the test sensor (board_cleanup.exs); returns how many there were
function boardCleanup(mac) {
  const run = spawnSync(
    "mix",
    ["run", "--no-start", "e2e/board_cleanup.exs", mac, String(SENSOR_ID)],
    {
      cwd: ROOT_DIR,
      encoding: "utf8",
    },
  );
  if (run.status !== 0)
    throw new Error(`board cleanup failed: ${run.stderr || run.stdout}`);
  const line = run.stdout.trim().split("\n").pop();
  console.log(line);
  return Number(line.match(/(\d+) readings/)[1]);
}

// --- Serial port of the board, shared by the setup commands and the browser bridge ---
execSync(`stty -F ${DEVICE} 115200 raw -echo -hupcl`);
const fd = openSync(DEVICE, "r+");
// tty streams are non blocking: an fs read stream would keep a thread blocked and Node
// could never exit
const input = new tty.ReadStream(fd);
const output = new tty.WriteStream(fd);
input.setRawMode?.(true);

let toBrowser = []; // bytes waiting for the page (only while the bridge is attached)
let bridged = false;
let text = ""; // lines seen by the setup commands
input.on("data", (chunk) => {
  if (bridged) toBrowser.push(...chunk);
  else text += chunk.toString("latin1");
});

// Sends a command and waits for its JSON reply. Log lines and late replies to earlier
// commands are skipped: `accept` tells this command's reply apart.
async function command(cmd, accept = () => true, timeout = 5000) {
  text = "";
  output.write(toCli(cmd) + "\n");
  const until = Date.now() + timeout;
  while (Date.now() < until) {
    for (const line of text.split("\n")) {
      const start = line.indexOf('{"s"');
      if (start < 0) continue;
      try {
        const reply = JSON.parse(line.slice(start));
        if (accept(reply)) return reply;
      } catch {
        // incomplete line: keep waiting
      }
    }
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error(`no reply to ${toCli(cmd)}`);
}

const t = checker(
  `Extract data via USB from the real board (${SECONDS} s of measurements)`,
);

// --- Prepare the node ---
const info = await command({ command: "info" }, (r) => "mc" in r);
t.check("board answers", info.s === "ok", `${info.mc} (${info.v})`);
boardCleanup(info.mc);
await command({
  command: "time",
  data: { action: "set", ts: Math.floor(Date.now() / 1000) },
});
await command({ command: "sensor", data: { action: "remove", id: SENSOR_ID } });
const added = await command({
  command: "sensor",
  data: {
    action: "add",
    id: SENSOR_ID,
    pin: 34,
    type: "e2e_board",
    driver: "analog",
    precision: 1,
    offset: 0,
    interval: INTERVAL_MS,
  },
});
t.check("test sensor added", added.s === "ok", added.m);

const before = await command(
  { command: "sync", data: { action: "status" } },
  (r) => "pd" in r,
);
console.log(`measuring for ${SECONDS} s (pending before: ${before.pd})`);
await new Promise((r) => setTimeout(r, SECONDS * 1000));
await command({ command: "sensor", data: { action: "remove", id: SENSOR_ID } });
await new Promise((r) => setTimeout(r, 500)); // the storage task writes what is queued
const ready = await command(
  { command: "sync", data: { action: "status" } },
  (r) => "pd" in r,
);
const expected = ready.pd;
t.check(
  "node recorded measurements",
  expected >= Math.floor((SECONDS * 1000) / INTERVAL_MS) * 0.8,
  `${expected} pending (seq ${ready.a + 1}..${ready.n - 1})`,
);

// --- Browser with navigator.serial bridged to the board ---
const { browser, page, errors } = await launch();
await page.exposeFunction("__boardRead", () => {
  const bytes = toBrowser;
  toBrowser = [];
  return bytes;
});
await page.exposeFunction("__boardWrite", (bytes) => {
  output.write(Buffer.from(bytes));
});
await page.addInitScript(() => {
  const port = {
    async open() {
      let closed = false;
      port.readable = new ReadableStream({
        async pull(controller) {
          while (!closed) {
            const bytes = await window.__boardRead();
            if (bytes.length) return controller.enqueue(Uint8Array.from(bytes));
            await new Promise((r) => setTimeout(r, 10));
          }
        },
        cancel() {
          closed = true;
        },
      });
      port.writable = new WritableStream({
        write: (chunk) => window.__boardWrite(Array.from(chunk)),
      });
    },
    async close() {},
  };
  Object.defineProperty(navigator, "serial", {
    value: {
      requestPort: async () => port,
      addEventListener() {},
      removeEventListener() {},
    },
  });
});
bridged = true;

await gotoLive(page, "/devices");
await page.click("#device-sync-link");
await page.waitForURL("**/devices/sync");
await waitForLiveView(page);
await page.click("#btn-connect");
await page.waitForSelector("#node-summary").catch(async (e) => {
  console.log(
    await page
      .locator("#serial-terminal")
      .textContent()
      .catch(() => "(no terminal)"),
  );
  throw e;
});
await page.waitForFunction(
  () => document.querySelector("#node-pending")?.textContent.trim() !== "—",
);
const shown = Number((await page.innerText("#node-pending")).trim());
t.check(
  "summary shows the node's pending measurements",
  shown === expected,
  `${shown} shown`,
);

const started = Date.now();
await page.click("#btn-extract");
await page.waitForSelector("#sync-result", { timeout: 300000 });
const seconds = (Date.now() - started) / 1000;
await page.waitForTimeout(500);
await shot(page, "board-sync-done");
const result = (await page.innerText("#sync-result")).replace(/\s+/g, " ");
if (process.env.BOARD_LOG) {
  const { writeFileSync } = await import("node:fs");
  writeFileSync(
    process.env.BOARD_LOG,
    await page.locator("#serial-terminal").textContent(),
  );
}
t.check("extraction finished", /Extraction finished/.test(result), result);
// Measurements taken before the clock was set (the board has no RTC: after a reset its clock
// is invalid until someone sets it) are counted and dropped by the server (decision D8)
const saved = Number(result.match(/(\d+) saved/)?.[1]);
const withoutTime = Number(
  result.match(/(\d+) without a valid time/)?.[1] || 0,
);
t.check(
  "every pending measurement accounted for",
  saved + withoutTime === expected,
  `${saved} saved + ${withoutTime} without a valid time`,
);
console.log(
  `throughput: ${(expected / seconds).toFixed(0)} measurements/s (${seconds.toFixed(1)} s)`,
);

// A second extraction finds nothing new
await page.click("#btn-extract");
await page.waitForFunction(
  () =>
    /0 saved/.test(document.querySelector("#sync-result")?.textContent || ""),
  null,
  { timeout: 60000 },
);
t.check("a second extraction stores nothing new", true);

// --- Back to the node: everything confirmed and released ---
await browser.close();
bridged = false;
const after = await command(
  { command: "sync", data: { action: "status" } },
  (r) => "pd" in r,
);
t.check(
  "node released everything",
  after.pd === 0 && after.a === ready.n - 1,
  `acked ${after.a}, pending ${after.pd}`,
);
const status = await command({ command: "status" }, (r) => "st" in r);
t.check(
  "node clock valid after the extraction",
  status.c?.v === true && Math.abs(status.c.t - Date.now() / 1000) < 60,
);

const stored = boardCleanup(info.mc);
t.check(
  "database got each saved measurement exactly once",
  stored === saved,
  `${stored} readings stored`,
);

await t.finish({ close: async () => {} }, errors);
input.destroy();
output.destroy();
