#!/usr/bin/env node
'use strict';

/**
 * 半夏小说网抓取示例（book/141896）
 *
 * 思路：不自己写 PBKDF2 暴力求解，也不使用纯 HTTP 请求。
 * 直接驱动本机真实的 Chrome/Edge，让页面里的 ALTCHA 组件自动完成工作量证明，
 * 浏览器拿到通行证后再在同一浏览器上下文里读取目录和章节。
 *
 * 目录页的章节链接是 `javascript:;`，真实地址由一段混淆脚本运行时解密。
 * 这里从浏览器内取得未执行脚本的原始 HTML，在 Node 的 vm 沙箱里用假 DOM
 * 执行该段脚本，捕获它解密出的章节 URL。
 */

const fs = require('fs');
const path = require('path');
const vm = require('vm');
const { chromium } = require('playwright-core');

const ORIGIN = 'https://www.banxia.tw';
const DEFAULT_BOOK_ID = '141896';
const DEFAULT_DELAY_MS = 800;

// ---------------------------------------------------------------------------
// 命令行参数
// ---------------------------------------------------------------------------

function printHelp() {
  console.log(`用法: node scrape.js [bookId] [选项]

参数:
  bookId            书籍 ID，默认 ${DEFAULT_BOOK_ID}
  --book <id>       同上
  --list            只解析并打印章节目录，不抓正文
  --start <n>       从第 n 章开始（从 1 开始计数），默认 1
  --limit <n>       最多抓取 n 章，默认全部
  --delay <ms>      章节之间的间隔毫秒数，默认 ${DEFAULT_DELAY_MS}
  --out <dir>       输出目录，默认 ./output/<bookId>
  --channel <name>  指定浏览器通道：chrome 或 msedge（默认自动尝试）
  --executable-path <file>  直接指定 Chromium/Chrome 可执行文件（Linux 服务器常用）
  --headed          显示浏览器窗口（默认无头）
  -h, --help        显示帮助

示例:
  node scrape.js 141896 --list
  node scrape.js 141896 --limit 2
  node scrape.js 141896 --start 3 --limit 5 --delay 1200
  node scrape.js 141896 --headed
`);
}

function parseArgs(argv) {
  const opts = {
    bookId: DEFAULT_BOOK_ID,
    out: null,
    start: 1,
    limit: Infinity,
    delay: DEFAULT_DELAY_MS,
    headed: false,
    list: false,
    channel: null,
    executablePath: null,
  };

  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--headed') {
      opts.headed = true;
    } else if (a === '--list') {
      opts.list = true;
    } else if (a === '-h' || a === '--help') {
      printHelp();
      process.exit(0);
    } else if (['--book', '--out', '--start', '--limit', '--delay', '--channel', '--executable-path'].includes(a)) {
      const v = argv[++i];
      if (v === undefined) throw new Error(`参数 ${a} 缺少取值`);
      if (a === '--book') opts.bookId = v;
      else if (a === '--out') opts.out = v;
      else if (a === '--channel') opts.channel = v;
      else if (a === '--executable-path') opts.executablePath = v;
      else {
        const n = Number(v);
        if (!Number.isInteger(n) || n < 0) throw new Error(`参数 ${a} 需要非负整数，收到: ${v}`);
        if (a === '--start') {
          if (n < 1) throw new Error('--start 必须 >= 1');
          opts.start = n;
        } else if (a === '--limit') {
          if (n < 1) throw new Error('--limit 必须 >= 1');
          opts.limit = n;
        } else if (a === '--delay') {
          opts.delay = n;
        }
      }
    } else if (!a.startsWith('-')) {
      opts.bookId = a;
    } else {
      throw new Error(`未知参数: ${a}（用 --help 查看用法）`);
    }
  }

  if (!/^\d+$/.test(String(opts.bookId))) throw new Error(`bookId 必须是数字: ${opts.bookId}`);
  return opts;
}

// ---------------------------------------------------------------------------
// 工具函数
// ---------------------------------------------------------------------------

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function decodeEntities(text) {
  return String(text)
    .replace(/&#x([0-9a-f]+);/gi, (_, hex) => String.fromCodePoint(parseInt(hex, 16)))
    .replace(/&#(\d+);/g, (_, dec) => String.fromCodePoint(Number(dec)))
    .replace(/&(amp|lt|gt|quot|apos|nbsp);/g, (_, name) => ({
      amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ',
    })[name]);
}

function sanitizeFilename(name) {
  const cleaned = String(name)
    .replace(/[\\/:*?"<>|\r\n\t]/g, '_')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 80);
  return cleaned || 'untitled';
}

// ---------------------------------------------------------------------------
// 浏览器与页面就绪等待
// ---------------------------------------------------------------------------

async function launchBrowser(opts) {
  const launchOptions = { headless: !opts.headed, args: [] };
  if (process.platform === 'linux') {
    // root / 容器 / 1C1G VPS：Chromium 需要关闭 setuid sandbox，并避免小 /dev/shm 导致崩溃
    launchOptions.args.push('--no-sandbox', '--disable-dev-shm-usage', '--disable-gpu');
  }

  const channels = [];
  if (opts.channel) channels.push(opts.channel);
  if (process.env.BROWSER_CHANNEL) channels.push(process.env.BROWSER_CHANNEL);
  channels.push('chrome', 'msedge');
  let lastErr = null;
  for (const channel of [...new Set(channels)]) {
    try {
      const browser = await chromium.launch({ ...launchOptions, channel });
      return { browser, channel };
    } catch (err) {
      lastErr = err;
    }
  }

  // Linux 纯服务端通常没有 Google Chrome / Edge，只有 Debian 包安装的 chromium
  const executables = [];
  if (opts.executablePath) executables.push(opts.executablePath);
  if (process.env.BROWSER_EXECUTABLE) executables.push(process.env.BROWSER_EXECUTABLE);
  if (process.env.CHROME_PATH) executables.push(process.env.CHROME_PATH);
  if (process.platform === 'linux') {
    executables.push(
      '/usr/bin/chromium',
      '/usr/bin/chromium-browser',
      '/usr/bin/google-chrome',
      '/usr/bin/google-chrome-stable',
      '/usr/lib/chromium/chromium'
    );
  }
  for (const executablePath of [...new Set(executables)]) {
    if (!fs.existsSync(executablePath)) continue;
    try {
      const browser = await chromium.launch({ ...launchOptions, executablePath });
      return { browser, channel: `executable:${executablePath}` };
    } catch (err) {
      lastErr = err;
    }
  }

  throw new Error(
    '无法启动本机 Chrome/Chromium/Edge。请确认已安装浏览器，' +
    '或用 --executable-path 指定可执行文件；也可执行 npx playwright-core install chromium 后重试。' +
    (lastErr ? ` 最后一个错误: ${lastErr.message}` : '')
  );
}

function buildUserAgent(channel, version) {
  const major = String(version || '159').split('.')[0];
  const isEdge = /edge|msedge/i.test(channel);
  const platform = process.platform === 'win32'
    ? 'Windows NT 10.0; Win64; x64'
    : process.platform === 'darwin'
      ? 'Macintosh; Intel Mac OS X 10_15_7'
      : 'X11; Linux x86_64';
  const brand = isEdge
    ? `Chrome/${major}.0.0.0 Safari/537.36 Edg/${major}.0.0.0`
    : `Chrome/${major}.0.0.0 Safari/537.36`;
  return `Mozilla/5.0 (${platform}) AppleWebKit/537.36 (KHTML, like Gecko) ${brand}`;
}

const catalogReady = async (page) =>
  (await page.locator('dl.book.chapterlist dd a').count()) > 0;

const chapterReady = async (page) =>
  await page.evaluate(() => {
    const root = document.querySelector('#rtext') || document.querySelector('.readcontent');
    if (!root) return false;
    // 章节正文由页面内脚本解密后注入；只有“↑返回頂部↑”时还不算就绪
    const text = (root.innerText || '').replace(/返回頂部|返回顶部/g, '').replace(/\s+/g, '');
    return text.length > 20;
  });

/**
 * 部分数据中心/VPS 出口在 ALTCHA 通过后还会收到“滑动验证”。
 * 该滑块不是拼图，只需按住 .handler 拖到轨道最右端，
 * 页面脚本自己会请求校验接口并 location.reload()。
 */
async function solveSliderIfPresent(page) {
  try {
    const handler = page.locator('#slider .handler');
    if ((await handler.count()) === 0) return false;
    const box = await handler.boundingBox();
    const track = await page.locator('#slider').boundingBox();
    if (!box || !track) return false;

    const startX = box.x + box.width / 2;
    const y = box.y + box.height / 2;
    const endX = track.x + track.width - box.width / 2;
    await page.mouse.move(startX, y);
    await page.mouse.down();
    const steps = 18;
    for (let i = 1; i <= steps; i++) {
      const x = startX + ((endX - startX) * i) / steps;
      // 轻微上下抖动，避免轨迹是完全水平的直线
      await page.mouse.move(x, y + Math.sin(i / 3) * 1.2);
      await sleep(22);
    }
    await sleep(120);
    await page.mouse.up();
    return true;
  } catch (_) {
    return false;
  }
}

/**
 * 等待页面真正可用：标题不再是 Verification，且目标 DOM 已出现。
 * 403 验证页由 ALTCHA 组件自动计算、POST 验证并 location.reload()；
 * 导航过程中 evaluate 可能短暂报 execution context destroyed，这里统一重试。
 */
async function waitForReady(page, readyFn, { timeout = 90000, label = '页面' } = {}) {
  const deadline = Date.now() + timeout;
  let lastErr = null;

  while (Date.now() < deadline) {
    try {
      const title = await page.title();
      if (/滑动验证/.test(title)) {
        await solveSliderIfPresent(page);
        await sleep(800);
        continue;
      }
      if (title && !/^Verification\b/i.test(title)) {
        const ok = await readyFn(page);
        if (ok) return title;
      }
    } catch (err) {
      lastErr = err;
    }
    await sleep(500);
  }

  throw new Error(
    `等待${label}超时（${timeout}ms）` + (lastErr ? `：${lastErr.message}` : '')
  );
}

async function gotoAndWait(page, url, readyFn, label, timeout = 90000) {
  let gotoErr = null;
  try {
    await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 60000 });
  } catch (err) {
    // 自动 reload 时偶尔会打断上一次导航，继续等待真实页面即可
    gotoErr = err;
  }

  try {
    return await waitForReady(page, readyFn, { timeout, label });
  } catch (err) {
    throw new Error(err.message + (gotoErr ? `（goto: ${gotoErr.message}）` : ''));
  }
}

/**
 * 章节页除了 ALTCHA 之外，还有一段“正文保护”脚本：
 * 它先检查 navigator.webdriver / window.__playwright / window.__pw_manual 等自动化标记，
 * 一旦命中就删除加密正文节点并直接 return，页面只剩“↑返回頂部↑”。
 * 在页面脚本运行前注册初始化脚本，把这些自动化标记还原成普通浏览器的值，
 * 页面自身的解密脚本就会正常执行并把正文渲染进 #rtext。
 */
async function installBrowserProfile(context) {
  await context.addInitScript(() => {
    try {
      Object.defineProperty(Navigator.prototype, 'webdriver', { get: () => false, configurable: true });
    } catch (_) { /* ignore */ }
    try {
      Object.defineProperty(navigator, 'webdriver', { get: () => false, configurable: true });
    } catch (_) { /* ignore */ }
    for (const key of ['__playwright', '__pw_manual', '_phantom', 'callPhantom', '__nightmare']) {
      try {
        delete window[key];
        Object.defineProperty(window, key, { value: undefined, configurable: true, writable: true });
      } catch (_) { /* ignore */ }
    }
  });
}

// ---------------------------------------------------------------------------
// 目录解析：从原始 HTML 解出被混淆的章节 URL
// ---------------------------------------------------------------------------

async function getRawCatalog(page, catalogUrl) {
  for (let attempt = 1; attempt <= 3; attempt++) {
    const raw = await page.evaluate(async (url) => {
      const res = await fetch(url, { credentials: 'include' });
      return await res.text();
    }, catalogUrl);

    if (/class="[^"]*chapterlist/i.test(raw) && /\bdata-[a-z0-9-]+=/i.test(raw)) {
      return raw;
    }

    // 通行证过期时，页面内 fetch 会直接拿到 403 验证 HTML。
    // 重新导航让浏览器页面自己跑一次 ALTCHA，再重试。
    await gotoAndWait(page, catalogUrl, catalogReady, '目录页（重新验证）');
    await sleep(500);
  }
  throw new Error('获取目录原始 HTML 失败（可能仍处于验证页）');
}

function extractBookTitle(raw, fallback) {
  const m = raw.match(/<h3[^>]*>\s*《([^》]+)》/);
  if (m) return decodeEntities(m[1]).trim();
  const f = String(fallback || '').match(/^《([^》]+)》/);
  return f ? f[1].trim() : String(fallback || '').trim();
}

/**
 * 目录页里每章的真实地址被一段随机变量名 + Base64/XOR 的脚本隐藏：
 *   - <dl class="book chapterlist" id="_随机" data-随机="...">
 *   - 每章 <a href="javascript:;" class="_随机" title="...">...</a>
 *   - 一段 IIFE 在运行时解密出章节 ID 列表，并绑定 isTrusted 的 click 处理器。
 * 我们在假 DOM 中运行这段脚本，触发它的 click 处理器，捕获 location.href。
 */
function decodeCatalog(raw) {
  const dlTag =
    (raw.match(/<dl\b[^>]*class="[^"]*\bchapterlist\b[^"]*"[^>]*>/i) || [])[0] ||
    (raw.match(/<dl\b[^>]*\bchapterlist\b[^>]*>/i) || [])[0];
  if (!dlTag) throw new Error('目录页里找不到 dl.book.chapterlist');

  const dlId = (dlTag.match(/\bid="([^"]+)"/) || [])[1];
  const dataMatch = dlTag.match(/\b(data-[a-z0-9-]+)\s*=\s*"([^"]*)"/i);
  if (!dlId || !dataMatch) throw new Error('目录页缺少混淆脚本所需的 id 或 data-* 属性');
  const dataName = dataMatch[1];
  const dataValue = dataMatch[2];

  const dlStart = raw.indexOf(dlTag);
  const dlEnd = raw.indexOf('</dl>', dlStart);
  const dlHtml = raw.slice(dlStart, dlEnd);

  const items = [...dlHtml.matchAll(/<dd\b[^>]*>\s*<a\b([^>]*)>([\s\S]*?)<\/a>\s*<\/dd>/gi)].map((m) => {
    const attrs = m[1];
    const title = decodeEntities((attrs.match(/\btitle="([^"]*)"/i) || [])[1] || '').trim();
    const text = decodeEntities(m[2].replace(/<[^>]+>/g, '').replace(/\s+/g, ' ').trim());
    return { title: title || text, text };
  });
  if (!items.length) throw new Error('目录页没有解析到任何章节');

  const firstATag = (dlHtml.match(/<dd\b[^>]*>\s*<a\b[^>]*>/i) || [])[0] || '';
  const itemClass = ((firstATag.match(/\bclass="([^"]+)"/i) || [])[1] || '').trim();
  if (!itemClass) throw new Error('目录页章节链接缺少 class');

  const inlineScripts = [...raw.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
    .filter((m) => !/\bsrc\s*=/i.test(m[1]))
    .map((m) => m[2]);
  const code = inlineScripts
    .filter((s) => s.includes('addEventListener') && s.includes('getElementById'))
    .sort((a, b) => b.length - a.length)[0];
  if (!code) throw new Error('找不到目录页的混淆脚本');

  const handlers = Object.create(null);
  const fakeClassList = { contains: () => true };
  const fakeItems = items.map(() => ({ classList: fakeClassList, parentNode: null }));
  const fakeDl = {
    classList: fakeClassList,
    getAttribute: (name) => (String(name).toLowerCase() === dataName.toLowerCase() ? dataValue : null),
    removeAttribute: () => {},
    querySelectorAll: (selector) => {
      const wanted = String(selector).replace(/^\./, '').trim();
      return itemClass.split(/\s+/).includes(wanted) ? fakeItems : [];
    },
    addEventListener: (type, fn) => {
      (handlers[type] = handlers[type] || []).push(fn);
    },
  };
  const fakeDocument = {
    getElementById: (id) => (id === dlId ? fakeDl : null),
    querySelectorAll: () => [],
    currentScript: null,
  };
  const fakeWindow = { location: { href: '' }, open: () => {} };
  const sandbox = {
    document: fakeDocument,
    window: fakeWindow,
    console: { log() {}, warn() {}, error() {} },
    // 混淆脚本可能使用浏览器全局的 atob/btoa；Node vm 沙箱默认没有
    atob: (s) => Buffer.from(String(s), 'base64').toString('latin1'),
    btoa: (s) => Buffer.from(String(s), 'latin1').toString('base64'),
  };

  vm.createContext(sandbox);
  vm.runInContext(code, sandbox, { timeout: 2000 });

  if (!handlers.click || !handlers.click.length) {
    throw new Error('混淆脚本没有绑定 click 处理器');
  }

  const urls = [];
  for (let i = 0; i < fakeItems.length; i++) {
    fakeWindow.location.href = '';
    const event = {
      isTrusted: true,
      target: fakeItems[i],
      ctrlKey: false,
      metaKey: false,
      shiftKey: false,
      preventDefault() {},
    };
    for (const fn of handlers.click) fn(event);
    const href = fakeWindow.location.href;
    if (!href || !href.startsWith('/') || href.startsWith('//')) {
      throw new Error(`第 ${i + 1} 章地址解码失败`);
    }
    urls.push(new URL(href, ORIGIN).href);
  }

  return {
    chapters: items.map((it, i) => ({ index: i + 1, title: it.title, url: urls[i] })),
  };
}

// ---------------------------------------------------------------------------
// 章节抓取
// ---------------------------------------------------------------------------

async function loadChapter(page, chapter) {
  await gotoAndWait(page, chapter.url, chapterReady, `第 ${chapter.index} 章`);

  const data = await page.evaluate(() => {
    const root = document.querySelector('#rtext') || document.querySelector('.readcontent');
    if (!root) return { title: '', paragraphs: [] };

    const titleEl = document.querySelector('#acontent h1') || document.querySelector('h1');
    const rawTitle = titleEl ? titleEl.textContent : '';
    const title = rawTitle
      .replace(/\s*[（(]\s*\d+\s*\/\s*\d+\s*[)）]\s*$/, '')
      .replace(/\s+/g, ' ')
      .trim();

    const paragraphs = [];
    for (const p of root.querySelectorAll('p')) {
      const text = (p.innerText || p.textContent || '')
        .replace(/\u00a0/g, ' ')
        .replace(/\s+/g, ' ')
        .trim();
      if (!text) continue;
      if (/^[↑⬆]?\s*返回頂部\s*[↑⬆]?$/.test(text)) continue;
      paragraphs.push(text);
    }

    // 兜底：极少数页面正文不是 <p> 包裹
    if (!paragraphs.length) {
      const text = (root.innerText || '').replace(/\u00a0/g, ' ');
      for (const line of text.split(/\r?\n/)) {
        const t = line.replace(/\s+/g, ' ').trim();
        if (t && !/^[↑⬆]?\s*返回頂部\s*[↑⬆]?$/.test(t)) paragraphs.push(t);
      }
    }

    return { title, paragraphs };
  });

  if (!data.paragraphs.length) throw new Error('正文为空');
  return data;
}

// ---------------------------------------------------------------------------
// 主流程
// ---------------------------------------------------------------------------

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const bookId = opts.bookId;
  const catalogUrl = `${ORIGIN}/indexlist/${bookId}/`;
  const bookUrl = `${ORIGIN}/book/${bookId}/`;

  const { browser, channel } = await launchBrowser(opts);
  let exitCode = 0;

  try {
    const version = browser.version();
    const userAgent = buildUserAgent(channel, version);
    const context = await browser.newContext({
      userAgent,
      viewport: { width: 1366, height: 900 },
      locale: 'zh-CN',
      timezoneId: 'Asia/Shanghai',
      extraHTTPHeaders: { 'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8' },
    });
    await installBrowserProfile(context);
    const page = await context.newPage();
    page.setDefaultTimeout(30000);
    page.setDefaultNavigationTimeout(60000);

    console.log(`浏览器: ${channel} ${version}（${opts.headed ? '有头' : '无头'}）`);
    console.log(`书籍页面: ${bookUrl}`);
    console.log(`目录页面: ${catalogUrl}`);

    const t0 = Date.now();
    await gotoAndWait(page, catalogUrl, catalogReady, '目录页');
    console.log(`页面就绪，用时 ${((Date.now() - t0) / 1000).toFixed(1)}s（若出现 Verification，由浏览器内 ALTCHA 自动完成）`);

    const raw = await getRawCatalog(page, catalogUrl);
    const bookTitle = extractBookTitle(raw, await page.title());
    const { chapters } = decodeCatalog(raw);
    console.log(`《${bookTitle}》共解析到 ${chapters.length} 章`);

    if (opts.list) {
      for (const ch of chapters) {
        console.log(`${String(ch.index).padStart(3, ' ')}. ${ch.title}  ${ch.url}`);
      }
      return;
    }

    const startIdx = opts.start - 1;
    const selected = chapters.slice(
      startIdx,
      opts.limit === Infinity ? undefined : startIdx + opts.limit
    );
    if (!selected.length) {
      console.log('没有匹配的章节（检查 --start / --limit）');
      return;
    }

    const outDir = path.resolve(opts.out || path.join(__dirname, 'output', String(bookId)));
    fs.mkdirSync(outDir, { recursive: true });
    console.log(`输出目录: ${outDir}`);

    const results = [];
    const failed = [];

    for (let i = 0; i < selected.length; i++) {
      const ch = selected[i];
      const label = `[${i + 1}/${selected.length}] 第${ch.index}章`;
      let ok = false;

      for (let attempt = 1; attempt <= 2 && !ok; attempt++) {
        try {
          const loaded = await loadChapter(page, ch);
          const title = loaded.title || ch.title;
          const text = loaded.paragraphs.join('\n\n');
          const record = {
            index: ch.index,
            title,
            url: ch.url,
            paragraphs: loaded.paragraphs,
            text,
          };
          const filename = `${String(ch.index).padStart(4, '0')}_${sanitizeFilename(title)}.txt`;
          fs.writeFileSync(
            path.join(outDir, filename),
            `${title}\n${'='.repeat(20)}\n\n${text}\n`,
            'utf8'
          );
          results.push(record);
          console.log(`${label} ${title}（${loaded.paragraphs.length} 段，${text.length} 字符）已保存`);
          ok = true;
        } catch (err) {
          console.error(`${label} 第 ${attempt} 次失败：${err.message}`);
          if (attempt < 2) await sleep(1500);
        }
      }

      if (!ok) failed.push(ch);
      if (i < selected.length - 1) {
        await sleep(opts.delay + Math.floor(Math.random() * Math.min(300, opts.delay * 0.5)));
      }
    }

    const fetchedAt = new Date().toISOString();
    const range = results.length
      ? `${results[0].index}-${results[results.length - 1].index}（本次成功 ${results.length} 章）`
      : '无';
    const header = `${bookTitle}\n来源：${bookUrl}\n抓取时间：${fetchedAt}\n章节范围：${range}\n\n`;
    const merged = header + results
      .map((r) => `${r.title}\n${'-'.repeat(20)}\n\n${r.text}`)
      .join('\n\n\n');

    fs.writeFileSync(path.join(outDir, 'book.txt'), merged, 'utf8');
    fs.writeFileSync(
      path.join(outDir, 'chapters.json'),
      JSON.stringify({ bookId, bookTitle, source: bookUrl, fetchedAt, chapters: results }, null, 2),
      'utf8'
    );

    console.log(`完成：成功 ${results.length} 章，失败 ${failed.length} 章`);
    console.log(`合并文本: ${path.join(outDir, 'book.txt')}`);
    console.log(`结构化数据: ${path.join(outDir, 'chapters.json')}`);

    if (failed.length) {
      console.error('失败章节：' + failed.map((c) => `第${c.index}章 ${c.title}`).join('；'));
      exitCode = 1;
    }
    process.exitCode = exitCode;
  } finally {
    await browser.close().catch(() => {});
  }
}

main().catch((err) => {
  console.error('错误：' + err.message);
  process.exitCode = 1;
});
