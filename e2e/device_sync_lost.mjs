// A node whose storage filled up (docs/tundra/PLAN.md, D4): it lost its oldest measurements
// and declares them with a SKIP frame. The extraction must store the rest, report the loss,
// release everything on the node, and Devices must flag the lost data.
import { installFakeNode } from "./fake_node.mjs";
import { checker, fakeMac, gotoLive, launch, shot } from "./support.mjs";

const TOTAL = 300;
const LOST = 120;
const MAC = fakeMac(6);
const t = checker("Extract from a node that lost data (storage full)");
const { browser, page, errors } = await launch();
await installFakeNode(page, { mac: MAC, measurements: TOTAL, lostThrough: LOST });

await gotoLive(page, "/devices/sync");
await page.click("#btn-connect");
await page.waitForFunction(
  () => document.querySelector("#node-pending")?.textContent.trim() !== "—",
);
await page.click("#btn-extract");
await page.waitForSelector("#sync-result", { timeout: 60000 });

const result = (await page.innerText("#sync-result")).replace(/\s+/g, " ");
t.check("extraction finished", /Extraction finished/.test(result), result);
t.check("the kept measurements were saved", result.includes(`${TOTAL - LOST} saved`));
t.check(
  "the lost run is reported",
  (await page.innerText("#sync-lost")).includes(`${LOST} measurement(s) lost`),
);
const node = await page.evaluate(() => window.__node);
t.check("node sent one SKIP", node.skips === 1, `skips ${node.skips}`);
t.check("node released everything", node.acked === TOTAL, `acked ${node.acked}`);
await shot(page.locator("#sync-result"), "device-sync-lost");

await gotoLive(page, "/devices");
const row = page.locator("#nodes-table tr", { hasText: MAC });
await row.waitFor();
t.check("Devices flags the lost data", (await row.innerText()).includes("Data lost"));

await t.finish(browser, errors);
