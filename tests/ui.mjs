import { chromium } from 'playwright';
import { mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
const artifacts = join(dirname(fileURLToPath(import.meta.url)), 'artifacts');
mkdirSync(artifacts, { recursive: true });
const browser = await chromium.launch({ channel: 'chrome', headless: true });
const errors = [];
try {
  for (const [width, height] of [[1920, 1080], [2560, 1440], [3840, 2160]]) {
    const page = await browser.newPage({ viewport: { width, height } });
    page.on('pageerror', e => errors.push(e.message));
    await page.goto('http://127.0.0.1:5198/');
    await page.getByRole('heading', { name: 'Incident · 024' }).waitFor();
    const dimensions = await page.evaluate(() => {
      const main = document.querySelector('main').getBoundingClientRect();
      const graph = document.querySelector('.graph').getBoundingClientRect();
      const details = document.querySelector('.details').getBoundingClientRect();
      return { main: main.toJSON(), graph: graph.toJSON(), details: details.toJSON(), overflow: document.documentElement.scrollWidth > innerWidth };
    });
    if (dimensions.overflow || dimensions.main.right > width || dimensions.main.bottom > height || dimensions.graph.width < 300) throw new Error(`Invalid layout at ${width}: ${JSON.stringify(dimensions)}`);
    await page.getByRole('button', { name: '放大', exact: true }).click();
    await page.getByRole('button', { name: '展开或折叠 Engage' }).click();
    if (await page.locator('.node-title', { hasText: 'Secure' }).count()) throw new Error('Collapse failed');
    await page.getByRole('button', { name: '展开或折叠 Engage' }).click();
    await page.getByRole('button', { name: '复位' }).click();
    await page.screenshot({ path: join(artifacts, `ui-${width}x${height}.png`) });
    await page.getByPlaceholder('输入 owner…').fill('missing');
    if (await page.locator('.machine-item').count()) throw new Error('Owner filter failed');
    await page.keyboard.press('Escape');
    if (await page.locator('main').count()) throw new Error('ESC did not close');
    console.log(`PASS UI ${width}x${height}: layout, zoom, collapse, owner filter, ESC`);
    await page.close();
  }
  const source = await browser.newPage();
  await source.goto('http://127.0.0.1:5198/');
  const fixtures = await source.evaluate(async () => (await import('/src/mock.ts')).mockMessages());
  await source.close();
  const production = await browser.newPage({ viewport: { width: 1920, height: 1080 } });
  production.on('pageerror', e => errors.push(e.message));
  const requests = [];
  await production.addInitScript(() => { window.GetParentResourceName = () => 'ExHFSM'; });
  await production.route(/^https:\/\/exhfsm\//i, async route => {
    requests.push({ url: route.request().url(), data: route.request().postDataJSON() });
    await route.fulfill({ status: 200, contentType: 'application/json', body: '{"ok":true}' });
  });
  await production.goto('http://127.0.0.1:5199/');
  if (await production.locator('main').count()) throw new Error('Production must start hidden');
  await production.evaluate(messages => messages.forEach(message => window.postMessage(message, '*')), fixtures);
  await production.getByRole('heading', { name: 'Incident · 024' }).waitFor();
  await production.locator('.machine-item').click();
  await production.getByRole('button', { name: /关闭/ }).click();
  await production.waitForTimeout(100);
  if (!requests.some(r => r.url.endsWith('/select')) || !requests.some(r => r.url.endsWith('/close'))) throw new Error('NUI callback resource routing failed');
  console.log('PASS production dist: hidden initially, real schema messages, GetParentResourceName select/close callbacks');
  await production.close();
  if (errors.length) throw new Error(errors.join('\n'));
} finally { await browser.close(); }
