// Checks in a real browser that the store keeps what is written to it.
import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { chromium } from "playwright";
import { serve } from "./serve.mjs";

let server;
let browser;
before(async () => {
  server = await serve(0);
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
});
after(async () => {
  await browser?.close();
  server?.close();
});

/** Opens the example in a new tab of `context`. */
async function open(context) {
  const page = await context.newPage();
  page.on("console", (message) => console.log(message.text()));
  await page.goto(`http://localhost:${server.address().port}/web/`);
  return page;
}

/** Waits for the page to show `text` in the element that `selector` finds. */
async function waitForText(page, selector, text) {
  await page.waitForFunction(
    ([selector, text]) => document.querySelector(selector).textContent.includes(text),
    [selector, text],
    { timeout: 120_000 },
  );
}

test("The count is still there after a reload", async () => {
  const page = await open(await browser.newContext());
  await waitForText(page, "#count", "0");
  await page.click("#add");
  await waitForText(page, "#count", "1");
  await page.reload();
  await waitForText(page, "#count", "1");

  // Enough to fill the store's file and have it rewritten.
  await page.click("#add-many");
  await waitForText(page, "#count", "10001");
  await page.reload();
  await waitForText(page, "#count", "10001");
  assert.equal(await page.textContent("#error"), "");
});

test("A second tab cannot open the store until the first one closes", async () => {
  const context = await browser.newContext();
  const first = await open(context);
  await first.click("#add");
  await waitForText(first, "#count", "1");

  const second = await open(context);
  await waitForText(second, "#error", "NoModificationAllowedError");

  await first.close();
  await second.reload();
  await waitForText(second, "#count", "1");
  assert.equal(await second.textContent("#error"), "");
});
