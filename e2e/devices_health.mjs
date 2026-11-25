// Node health in Devices: a simulated isolated node with a low battery and data it has not
// synchronized reports its status over USB (/devices/sync); Devices must show the battery,
// storage, "last seen" and the matching alerts, and the node modal its report history.
// A second node hibernating on a critical battery, which lost measurements, shows those alerts.
import { installFakeNode } from "./fake_node.mjs";
import {
  BASE_URL,
  checker,
  fakeMac,
  gotoLive,
  launch,
  shot,
} from "./support.mjs";

const MAC = fakeMac(2);
const CRITICAL_MAC = fakeMac(5);
const t = checker("Node health in Devices");
const { browser, page, errors } = await launch({
  viewport: { width: 1400, height: 900 },
});
await installFakeNode(page, {
  mac: MAC,
  measurements: 50,
  battery: { mv: 3610, p: 15 },
});

// Connecting is enough: the screen saves the `status` the node reports
await gotoLive(page, "/devices/sync");
await page.click("#btn-connect");
await page.waitForFunction(() =>
  document.querySelector("#node-battery")?.textContent.includes("15%"),
);
t.check("status received over USB", true);

await gotoLive(page, "/devices");
await page.waitForSelector("#nodes-table");
const row = page.locator("#nodes-table tr", { hasText: MAC });
await row.waitFor();
const text = (await row.innerText()).replace(/\s+/g, " ");
t.check("battery shown", text.includes("15%"), text);
t.check("storage and pending shown", text.includes("50 pending"));
t.check("seen just now", text.includes("just now"));
t.check("low battery alert", text.includes("Low battery"));
t.check(
  "sync overdue alert (pending data never synchronized)",
  text.includes("Sync overdue"),
);
await shot(page, "devices-health");

await row.locator("[id^=manage-node-]").click();
await page.waitForSelector("#node-health-reports");
t.check(
  "node modal lists the report",
  (await page.innerText("#node-health-reports")).includes("3610 mV"),
);
await shot(page, "devices-health-modal");

// Second node: critical battery (hibernating) and measurements dropped before being stored
const critical = await browser.newPage({ viewport: { width: 1400, height: 900 } });
critical.on("pageerror", (e) => errors.push(e.message));
await installFakeNode(critical, {
  mac: CRITICAL_MAC,
  battery: { mv: 3350, p: 1 },
  dropped: 4,
  lowPower: true,
});
await gotoLive(critical, "/devices/sync");
await critical.click("#btn-connect");
await critical.waitForFunction(() =>
  document.querySelector("#node-battery")?.textContent.includes("1%"),
);
await gotoLive(critical, "/devices");
const criticalRow = critical.locator("#nodes-table tr", { hasText: CRITICAL_MAC });
await criticalRow.waitFor();
const criticalText = (await criticalRow.innerText()).replace(/\s+/g, " ");
t.check("critical battery alert", criticalText.includes("Battery critical"), criticalText);
t.check("no plain low battery alert when critical", !criticalText.includes("Low battery"));
t.check("dropped measurements alert", criticalText.includes("Data dropped"));
await shot(criticalRow, "devices-health-critical");

await t.finish(browser, errors);
