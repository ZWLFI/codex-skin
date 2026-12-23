// Run with the Node bundled in ChatGPT.app. Uses the installed app's actual CSS.
const fs = require('node:fs');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { chromium } = require('/Applications/ChatGPT.app/Contents/Resources/cua_node/lib/node_modules/playwright');

async function main() {
  const resources = '/Applications/ChatGPT.app/Contents/Resources';
  const webArchive = `${resources}/webview.asar`;
  const archive = fs.openSync(fs.existsSync(webArchive) ? webArchive : `${resources}/app.asar`, 'r');
  const prefix = Buffer.alloc(16);
  fs.readSync(archive, prefix, 0, 16, 0);
  const header = Buffer.alloc(prefix.readUInt32LE(12));
  fs.readSync(archive, header, 0, header.length, 16);
  const webview = JSON.parse(header).files.webview.files;
  const assets = webview.assets.files;
  const entries = function* (files) {
    for (const [name, entry] of Object.entries(files)) {
      if (entry.files) yield* entries(entry.files);
      else yield [name, entry];
    }
  };
  const readEntry = entry => {
    const data = Buffer.alloc(entry.size);
    fs.readSync(archive, data, 0, data.length, 8 + prefix.readUInt32LE(4) + Number(entry.offset));
    return data.toString();
  };
  // The document establishes layer precedence before any lazy CSS chunk loads.
  const layerOrder = readEntry(webview['index.html']).match(/@layer[^;]+;/)?.[0];
  assert(layerOrder, 'Updated app cascade order needs inspection');
  // Releases may use either descriptive chunk names or content hashes.
  const styles = layerOrder + '\n' + [...new Set([...entries(assets)].filter(([name]) => name.endsWith('.css')).map(([, entry]) => readEntry(entry)))].join('\n');
  fs.closeSync(archive);
  const componentClass = name => styles.match(new RegExp(`\\.(?:_${name}_\\w+|${name}-[\\w-]+)`))?.[0].slice(1);
  // New shells paint the pane fill on ::before and its outline on ::after.
  const backingClass = styles.match(/\.(backing-[\w-]+)::?before\{[^}]*background:var\(--color-surface\)/)?.[1];
  const hasSurfaceBacking = !!backingClass || styles.includes('[data-app-shell-surface-backing]');
  const workspace = componentClass('WorkspaceContent');
  const surface = componentClass('MainContentSurface') ?? 'bg-surface';
  const fade = componentClass('MainContentTopFade');
  const topBackground = styles.match(/\.(background-[\w-]+),\.floatingHeader-[^{]+\{background-image:linear-gradient/)?.[1];
  const footerBackground = styles.match(/\.(background-[\w-]+)\{top:(?:var\(--thread-footer-background-top,|calc\()/)?.[1];
  const footerFade = styles.match(/\.(fade-[\w-]+)\{height:[^}]+--tw-gradient-position:to top/)?.[1];
  const composerFooter = styles.match(/\.(footer-[\w-]+):has\(\[data-thread-composer-backdrop\] \[data-composer-body\]\):before\{background:linear-gradient/)?.[1];
  assert(footerBackground && footerFade, 'Updated footer gradients need inspection');
  assert(composerFooter, 'Updated composer footer needs inspection');
  assert(hasSurfaceBacking || (workspace && fade && topBackground), 'Updated app layout needs inspection');
  const topFadeClasses = hasSurfaceBacking
    ? 'pointer-events-none absolute top-0 bg-[image:var(--app-shell-content-fade,linear-gradient(to_bottom,currentColor,transparent))] text-surface'
    : `${fade} ${topBackground}`;
  const binary = process.env.CODEX_SKIN_TEST_BINARY || `${__dirname}/dist/Codex Skin.app/Contents/MacOS/CodexBackground`;
  const script = execFileSync(binary, ['--print-injection-script'], { encoding: 'utf8' });
  const clear = execFileSync(binary, ['--print-injection-script', '--clear'], { encoding: 'utf8' });
  const probe = execFileSync(binary, ['--print-probe-script'], { encoding: 'utf8' });
  const browser = await chromium.launch({ channel: 'chrome', headless: true });
  try {
    const page = await browser.newPage();
    assert.deepEqual(await page.evaluate(script), { ready: false }, 'An unmounted page is not a successful application');
    await page.setContent(`<html data-codex-window-type="electron" data-codex-os="darwin"><head></head><body>
      <div class="macos-window-backdrop" inert></div><div id="root">
      <div data-app-shell-frame data-app-shell-page-surface="true" data-app-shell-unified-tab-strip="true">
        <aside class="app-shell-left-panel"><nav class="sidebar-navigation">Sidebar</nav></aside>
        ${hasSurfaceBacking ? `<div data-app-shell-surface-backing aria-hidden="true" class="${backingClass ?? 'bg-surface'} pointer-events-none absolute inset-y-0 end-0 rounded-s-xl-base" style="inset-inline-start:140px"></div>` : ''}
        <header data-app-shell-main-titlebar><button id="title-button">Title</button></header>
        <div aria-hidden="true" data-app-shell-fade class="pointer-events-none absolute inset-x-0 top-0 z-20 h-(--app-shell-content-fade-height) bg-[image:var(--app-shell-content-fade)] text-surface" style="--app-shell-content-fade:linear-gradient(to bottom,currentColor,transparent)"></div>
        <main data-app-shell-main-surface="default" class="${surface}">
          <div id="top-fade" aria-hidden="true" class="${topFadeClasses}"></div>
          <div id="chat-body" class="${hasSurfaceBacking ? "electron:before:bg-surface electron:before:top-toolbar electron:before:content-['']" : workspace}"><button id="click-test">Click</button><div id="card" class="bg-surface">Card</div></div>
        </main>
      </div></div></body></html>`);
    await page.addStyleTag({ content: styles });
    await page.addStyleTag({ content: ':root {--color-surface:rgb(255,255,255);--color-surface-secondary:rgb(240,240,240);--color-surface-tertiary:rgb(230,230,230)} :root[data-theme="dark"] {--color-surface:rgb(25,25,25)}' });
    const nativeWindowBackdrop = page.locator('.macos-window-backdrop');
    assert.equal(await nativeWindowBackdrop.evaluate(el => getComputedStyle(el).opacity), '0');
    const topFade = () => page.locator('#top-fade').evaluate(el => getComputedStyle(el).backgroundImage);
    const shellFade = () => page.locator('[data-app-shell-fade]').evaluate(el => getComputedStyle(el).backgroundImage);
    const hasShellFade = styles.includes('[data-app-shell-fade]');
    if (hasShellFade) assert.match(await shellFade(), /linear-gradient/, 'Reproduce the visible title bar gradient');
    const pseudoBackground = () => page.locator('#chat-body').evaluate(el => getComputedStyle(el, '::before').backgroundColor);
    const backing = page.locator('[data-app-shell-surface-backing]');
    const backingColor = () => backing.evaluate((el, pseudo) => getComputedStyle(el, pseudo).backgroundColor, backingClass ? '::before' : null);
    const backingOutline = () => backing.evaluate(el => getComputedStyle(el, '::after').outline);
    assert.match(await topFade(), /linear-gradient/, 'Reproduce the actual top fade');
    if (hasSurfaceBacking) assert.equal(await backingColor(), 'rgb(255, 255, 255)', 'Reproduce the white chat panel');
    assert.notEqual(await pseudoBackground(), 'rgba(0, 0, 0, 0)', 'Reproduce the new opaque workspace layer');
    await page.locator('main').evaluate(el => el.insertAdjacentHTML('beforeend', '<div class="thread-scroll-container"><div class="bg-gradient-to-t from-surface" id="bottom-fade"></div><div data-thread-scroll-footer="true"><div id="footer-backdrop" class="pointer-events-none absolute bg-surface"></div><div data-composer-layout="multiline" class="bg-surface">Input</div></div></div>'));
    await page.addStyleTag({ content: '#bottom-fade{background-image:linear-gradient(to top,white,transparent)}#footer-backdrop,[data-composer-layout]{background-color:white}' });
    await page.locator('.thread-scroll-container').evaluate(el => el.insertAdjacentHTML('beforeend', '<div id="new-bottom-fade" class="_background_updated_2 _fade_updated_2 pointer-events-none absolute from-surface" style="background-image:linear-gradient(to top,white,transparent)"></div>'));
    await page.locator('.thread-scroll-container').evaluate((el, { footerBackground, footerFade }) => el.insertAdjacentHTML('beforeend', `<div id="current-bottom-fade" aria-hidden="true" class="${footerBackground} ${footerFade} pointer-events-none absolute from-surface" style="--tw-gradient-stops: white, transparent"></div>`), { footerBackground, footerFade });
    assert.match(await page.locator('#current-bottom-fade').evaluate(el => getComputedStyle(el).backgroundImage), /linear-gradient/, 'Reproduce the actual footer fade');
    // The composer wrapper lives inside the transcript or beside it in compact mode.
    for (const [selector, mode] of [['.thread-scroll-container', 'default'], ['main', 'compact']]) {
      await page.locator(selector).evaluate((el, { composerFooter, mode }) => el.insertAdjacentHTML('beforeend', `
        <div class="${composerFooter} pointer-events-none absolute" data-test-footer="${mode}">
          <div data-thread-scroll-footer="true">
            <div data-thread-composer-backdrop="true" class="pointer-events-auto">
              <div data-composer-body><input aria-label="${mode} composer" style="background:white"></div>
            </div>
          </div>
        </div>`), { composerFooter, mode });
    }
    await page.addStyleTag({ content: '[data-test-footer]{inset-inline:0;height:64px;padding-inline:36px}[data-test-footer="default"]{top:64px}[data-test-footer="compact"]{top:168px}' });
    const composerBackdrop = async () => page.locator('[data-test-footer]').evaluateAll(footers => footers.map(footer => ({
      gradient: getComputedStyle(footer, '::before').backgroundImage,
      fill: getComputedStyle(footer, '::after').backgroundColor,
    })));
    const nativeBackdrop = await composerBackdrop();
    for (const { gradient, fill } of nativeBackdrop) {
      assert.match(gradient, /linear-gradient/, 'Reproduce the composer wrapper gradient');
      assert.equal(fill, 'rgb(255, 255, 255)', 'Reproduce the white fill under the composer');
    }
    for (const theme of ['light', 'dark']) {
      await page.locator('html').evaluate((el, theme) => el.dataset.theme = theme, theme);
      await page.evaluate(clear);
      const surfaceColor = theme === 'dark' ? 'rgb(25, 25, 25)' : 'rgb(255, 255, 255)';
      if (hasSurfaceBacking) assert.equal(await backingColor(), surfaceColor);
      const nativeOutline = backingClass && await backingOutline();
      await page.evaluate(script);
      if (hasSurfaceBacking) assert.equal(await backingColor(), 'rgba(0, 0, 0, 0)', 'The wallpaper must show through the chat panel');
      if (backingClass) assert.equal(await backingOutline(), nativeOutline, 'Keep the pane outline');
      assert.equal(await page.locator('#card').evaluate(el => getComputedStyle(el).backgroundColor), surfaceColor, 'Keep message cards opaque');
      assert.deepEqual(await composerBackdrop(), Array(2).fill({ gradient: 'none', fill: 'rgba(0, 0, 0, 0)' }));
      assert.equal(await page.locator('#bottom-fade').evaluate(el => getComputedStyle(el).backgroundImage), 'none');
      assert.equal(await page.locator('#new-bottom-fade').evaluate(el => getComputedStyle(el).backgroundImage), 'none');
      assert.equal(await page.locator('#current-bottom-fade').evaluate(el => getComputedStyle(el).backgroundImage), 'none');
      assert.equal(await page.locator('#footer-backdrop').evaluate(el => getComputedStyle(el).backgroundColor), 'rgba(0, 0, 0, 0)');
      assert.equal(await page.locator('[data-composer-layout]').evaluate(el => getComputedStyle(el).backgroundColor), 'rgb(255, 255, 255)');
      if (hasShellFade) assert.equal(await shellFade(), 'none', 'Clear the visible title bar gradient');
      const titleButton = page.locator('#title-button');
      await titleButton.click();
      assert.equal(await titleButton.evaluate(el => el === document.activeElement), true);
      assert.equal(await topFade(), 'none');
      assert.equal(await pseudoBackground(), 'rgba(0, 0, 0, 0)');
      for (const selector of ['[data-app-shell-frame]', 'main', 'aside', 'nav', 'header']) {
        assert.equal(await page.locator(selector).evaluate(el => getComputedStyle(el).backgroundColor), 'rgba(0, 0, 0, 0)', selector);
      }
      assert.equal(await page.locator('#codex-background-layer').evaluate(el => getComputedStyle(el).opacity), '0.42');
      await page.evaluate(() => document.querySelector('#click-test').onclick = () => document.body.dataset.clicked = 'yes');
      await page.locator('#click-test').click();
      assert.equal(await page.locator('body').getAttribute('data-clicked'), 'yes');
    }
    for (const mode of ['default', 'compact']) {
      const input = page.getByRole('textbox', { name: `${mode} composer` });
      assert.equal(await input.evaluate(el => getComputedStyle(el).backgroundColor), 'rgb(255, 255, 255)');
      await input.click();
      await input.pressSequentially('Test');
      assert.equal(await input.inputValue(), 'Test');
    }
    await page.evaluate(script);
    assert.equal(await page.locator('#codex-background-layer').count(), 1);
    assert.deepEqual(await page.evaluate(probe), { active: true });
    // The macOS renderer writes inline opacity when the window changes focus.
    for (const opacity of ['1', '0', '1']) {
      const paintedState = await nativeWindowBackdrop.evaluate((el, nextOpacity) => {
        el.style.opacity = nextOpacity;
        const image = document.querySelector('#codex-background-layer');
        return [getComputedStyle(el).opacity, getComputedStyle(image).opacity];
      }, opacity);
      assert.deepEqual(paintedState, ['0', '0.42'], 'Keep the configured wallpaper visible through focus changes');
    }
    await page.locator('#codex-background-layer').evaluate(el => el.remove());
    assert.deepEqual(await page.evaluate(probe), { ready: false });
    await page.evaluate(script);
    assert.equal(await page.locator('#codex-background-layer').count(), 1, 'Restore the layer after page remount');
    await page.locator('html').evaluate(el => el.dataset.theme = 'light');
    await page.evaluate(clear);
    assert.deepEqual(await page.evaluate(probe), { active: false });
    assert.equal(await page.locator('#codex-background-layer').count(), 0);
    assert.equal(await nativeWindowBackdrop.evaluate(el => getComputedStyle(el).opacity), '1', 'Clear restores the inactive window backdrop');
    assert.deepEqual(await composerBackdrop(), nativeBackdrop, 'Clear restores the native composer wrapper');
    assert.match(await page.locator('#new-bottom-fade').evaluate(el => getComputedStyle(el).backgroundImage), /linear-gradient/, 'Clear restores the native footer fade');
    assert.match(await page.locator('#current-bottom-fade').evaluate(el => getComputedStyle(el).backgroundImage), /linear-gradient/);
    if (hasShellFade) assert.match(await shellFade(), /linear-gradient/, 'Clear restores the native title bar gradient');
    assert.match(await topFade(), /linear-gradient/);
    if (hasSurfaceBacking) assert.equal(await backingColor(), 'rgb(255, 255, 255)', 'Clear restores the chat panel');
    assert.notEqual(await pseudoBackground(), 'rgba(0, 0, 0, 0)', 'Clear restores app styling');
    const frame = page.locator('[data-app-shell-frame]');
    await frame.evaluate(el => {
      el.innerHTML = '<nav data-app-navigation-rail><button>Menu</button></nav><header data-app-shell-titlebar>Title</header><div id="message">Message</div><div id="composer">Input</div>';
    });
    await page.addStyleTag({ content: '[data-app-shell-frame]{--thread-content-max-width:48rem}[data-app-navigation-rail]{width:52px}[data-app-shell-titlebar]{height:44px}#message,#composer{width:100%;max-width:var(--thread-content-max-width)}' });
    const sizes = () => page.evaluate(() => ['[data-app-navigation-rail]', '[data-app-shell-titlebar]', '#message', '#composer'].map((s,i) => {const r=document.querySelector(s).getBoundingClientRect();return i===1?r.height:r.width}));
    const originalSizes = await sizes();
    const compact = execFileSync(binary, ['--print-injection-script', '--compact', '--clear'], { encoding: 'utf8' });
    await page.evaluate(compact);
    assert.deepEqual(await sizes(), [26,22,1152,1152]);
    await page.evaluate(compact);
    assert.deepEqual(await sizes(), [26,22,1152,1152], 'Reapply must not compound scaling');
    await page.locator('[data-app-navigation-rail] button').click();
    await page.evaluate(clear);
    assert.deepEqual(await sizes(), originalSizes, '100% restores original layout');
    // The reserved space must collapse too, including with no background selected.
    await frame.evaluate(el => el.insertAdjacentHTML('beforeend', '<aside id="threads">Threads</aside><div data-app-shell-main-titlebar>Header</div><div data-app-shell-tab-row>Tabs</div><button id="restore-test">Content action</button><div id="reserved-space"></div>'));
    await page.addStyleTag({ content: '[data-app-shell-frame]{--app-shell-navigation-rail-width:52px;--height-titlebar:44px;--app-shell-titlebar-height:var(--height-titlebar)}#reserved-space{margin-left:var(--app-shell-navigation-rail-width);margin-top:var(--app-shell-titlebar-height)}' });
    await frame.evaluate(el => el.insertAdjacentHTML('beforeend', '<div class="Layout-fixture" style="--app-shell-header-height:52px;--app-shell-main-content-frame-top-offset:44px"><div id="hidden-header-gap"></div><div id="hidden-frame-gap" class="MainContentFrame-fixture"></div></div>'));
    await page.addStyleTag({ content: '#hidden-header-gap{padding-top:var(--app-shell-header-height)}#hidden-frame-gap{margin-top:var(--app-shell-main-content-frame-top-offset)}' });
    for (const args of [['--hide-rail'], ['--hide-top'], ['--hide-rail', '--hide-top']]) {
      const hidden = execFileSync(binary, ['--print-injection-script', '--clear', ...args], { encoding: 'utf8' });
      await page.evaluate(hidden);
      const hideRail = args.includes('--hide-rail'), hideTop = args.includes('--hide-top');
      assert.equal(await page.locator('[data-app-navigation-rail]').isVisible(), !hideRail);
      for (const s of ['[data-app-shell-titlebar]', '[data-app-shell-main-titlebar]', '[data-app-shell-tab-row]']) {
        assert.equal(await page.locator(s).isVisible(), !hideTop, s);
      }
      assert.equal(await page.locator('#threads').isVisible(), true, 'Keep the conversation list');
      assert.deepEqual(await page.locator('#reserved-space').evaluate(el => [getComputedStyle(el).marginLeft, getComputedStyle(el).marginTop]), [hideRail ? '0px' : '52px', hideTop ? '0px' : '44px']);
      assert.equal(await page.locator('#hidden-header-gap').evaluate(el => getComputedStyle(el).paddingTop), hideTop ? '0px' : '52px');
      assert.equal(await page.locator('#hidden-frame-gap').evaluate(el => getComputedStyle(el).marginTop), hideTop ? '0px' : '44px');
      await page.locator('#restore-test').click();
      await page.evaluate(hidden);
      assert.deepEqual(await page.evaluate(probe), { active: false });
    }
    await page.evaluate(clear);
    assert.deepEqual(await sizes(), originalSizes, 'Restore hidden bars and previous dimensions');
    assert.equal(await page.locator('[data-app-shell-tab-row]').isVisible(), true);
    assert.equal(await page.locator('#hidden-header-gap').evaluate(el => getComputedStyle(el).paddingTop), '52px');
    assert.equal(await page.locator('#hidden-frame-gap').evaluate(el => getComputedStyle(el).marginTop), '44px');
    assert.deepEqual(await page.locator('#reserved-space').evaluate(el => [getComputedStyle(el).marginLeft, getComputedStyle(el).marginTop]), ['52px', '44px']);
    console.log('layout test passed: actual app CSS, light/dark, opacity, clicks, reapply, clear');
  } finally {
    await browser.close();
  }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
