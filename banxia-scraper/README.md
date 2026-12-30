# 半夏小说网（banxia.tw）ALTCHA 验证与抓取示例

针对 `https://www.banxia.tw/book/141896/` 实测可用的抓取脚本：**用本机真实 Chrome/Chromium/Edge（支持 Linux 无头）自动通过验证，再解析目录和章节正文。**

## 一、页面到底用了什么验证

1. 直接请求会返回 `403`，响应头包含 `server: Edge/1.1.44`、`x-mitigated: challenge`、`cache-control: no-store`。
2. 页面标题为 `Verification`，内嵌 ALTCHA 组件（`altcha-checkbox-altcha`），提示 “Please wait a moment, verification is in progress”。
3. 该站点使用的不是 ALTCHA v1 的 `SHA-256(salt + number)`，而是 **ALTCHA PoW v2 的 `PBKDF2/SHA-256` 变体**：
   - `password = nonce_bytes + counter`（`uint32` 大端）
   - `PBKDF2-HMAC-SHA256(password, salt, iterations=cost, dkLen=keyLength)`
   - 结果的前缀要等于 `keyPrefix`
4. 浏览器自动求解后，把 `base64(JSON)` 形式的 `{ challenge, solution }` POST 到 `/aegis_altcha_verify?rule_uuid=...`，成功拿到 `__ct_ac_alt` 通行证 Cookie，然后页面自动 `location.reload()`。
5. 章节页还有第二层“正文保护”：返回的 HTML 里 `#rtext` 中只有一个带加密数据的 `<div data-随机="...">` 和一段约 10KB 的内联脚本。该脚本开头会检查 `navigator.webdriver === true || window.__playwright || window.__pw_manual || ...`，一旦命中就删除加密正文节点并直接返回，页面只剩“↑返回頂部↑”；未命中时才用自定义 Base64/XOR 解密出 JSON、还原正文 HTML 并插入页面，同时绑定上一章/下一章。

实测数据：

- 无头 Chrome 拿到的 challenge：`cost=1000`、`keyLength=32`，约 1.5 秒内解出，`solution.counter=752`、`solution.time=607ms`。
- 用纯 Node 的 `fetch` 请求时，服务端根据 TLS 指纹（challenge 里的 `ja4` 字段不同）下发了不同 challenge，暴力跑了约 120 万个 counter 仍未命中。
- 把浏览器拿到的全部 Cookie（包括 `__ct_ac_alt`）复制给 Node `fetch`，依然返回 `403 Verification`。说明通行证和浏览器指纹/IP 等绑定，**纯 HTTP 客户端（requests、axios、Node fetch）不能直接复用**。
- `0xagil/altcha-solver` 是 Rust 实现的 ALTCHA **v1** 经典 SHA-256 求解器，不支持这里的 PBKDF2/SHA-256 v2，也不解决指纹绑定问题，所以没有使用。

## 二、为什么选 Playwright 驱动真实浏览器

- 让真实浏览器自己执行页面里的 ALTCHA 脚本，几秒内自动完成，不需要手写 PoW。
- 同一浏览器上下文自动持有通行证，后续目录、章节请求都能直接通过。
- **VPS 数据中心 IP 实测**：ALTCHA 通过后还会收到一个 `403 滑动验证` 页。该滑块不是拼图，只需把 `.handler` 拖到轨道最右端，页面脚本会请求校验接口并 `location.reload()`；脚本里的 `solveSliderIfPresent()` 会自动完成这一步。
- 通过 `context.addInitScript()` 在页面脚本执行前把 `navigator.webdriver` 等自动化标记还原为普通浏览器的值，避免章节正文保护脚本把正文删掉。
- 目录页的章节链接是 `javascript:;`，真实地址由一段混淆脚本运行时解密，纯静态解析拿不到 URL。脚本从浏览器内取原始 HTML，在 Node `vm` 假 DOM 中运行这段解密脚本，得到全部 26 章的 `/read/141896/<id>.html` 地址。站点当前版本的混淆脚本会用 `atob()`，因此 `vm` 沙箱里显式注入了 `atob` / `btoa`。
- 正文解密渲染后在章节页的 `#rtext` / `.readcontent` 中，逐段提取 `<p>` 并去掉“↑返回頂部↑”等非正文内容；等待条件要求去掉“返回頂部”后的正文长度大于 20 字符，避免过早读到空壳。

## 三、安装与使用

环境要求：Node.js ≥ 20，系统已安装 Chrome、Chromium 或 Edge。`playwright-core` 不下载浏览器，直接使用系统已安装的浏览器。

```bash
cd banxia-scraper
npm install
```

### Linux / Debian 13 VPS（纯服务端、无桌面，已实测）

Linux 下脚本会自动查找 `/usr/bin/chromium`、`/usr/bin/chromium-browser`、`/usr/bin/google-chrome` 等，并自动添加 `--no-sandbox --disable-dev-shm-usage --disable-gpu`；也可以手动指定：

```bash
node scrape.js --list 141896 --executable-path /usr/bin/chromium
```

下面是在 Debian 13 上从零部署的步骤（`/opt/banxia-scraper` 是示例安装目录）：

```bash
# 1. 系统 Chromium（已有可跳过；实测版本 156.0.8078.129）
apt-get update && apt-get install -y chromium

# 2. 便携 Node.js 22，不通过 apt 安装 300 多个 npm 依赖包
mkdir -p /opt/banxia-scraper && cd /tmp
curl -fsSLO https://nodejs.org/dist/v22.24.0/node-v22.24.0-linux-x64.tar.xz
tar -xJf node-v22.24.0-linux-x64.tar.xz -C /opt/banxia-scraper
mv /opt/banxia-scraper/node-v22.24.0-linux-x64 /opt/banxia-scraper/node
export PATH=/opt/banxia-scraper/node/bin:$PATH

# 3. 把本目录的 scrape.js、package.json、package-lock.json 上传到 /opt/banxia-scraper 后安装依赖
cd /opt/banxia-scraper
npm install --omit=dev --no-audit --no-fund

# 4. 先看目录，再抓整本
node scrape.js --list 141896
node scrape.js 141896
```

无头模式不需要 Xvfb / 桌面环境；`--headed` 才需要图形环境。单浏览器顺序抓取资源占用不高，小内存 VPS 建议不要并发多个浏览器，必要时增加 swap。

### 实测记录（Debian 13 VPS，2026-12-30）

- 环境：Debian 13 trixie、Node v22.24.0（便携版）、Chromium 156.0.8078.129；服务器实际可见 4 核 / 约 12 GiB 内存（与最初以为的 1C1G 不同）。
- `node scrape.js --list 141896`：约 2–5 秒通过 ALTCHA（+ 数据中心 IP 触发的滑块）并解析出 26 章。
- `node scrape.js 141896`：约 48 秒完成，**26/26 章成功，0 失败**；每章正文约 2011–2452 个非空白字符；输出共 26 个单章 txt + `book.txt` + `chapters.json`，约 744 KB。
- FlareSolverr-Go 对比测试：本机已部署的 FlareSolverr-Go 默认 `request.get` 约 2.2 秒就返回 `403 Verification`（ALTCHA 尚未完成）；加 `waitInSeconds:10` 或 `waitForSelector:"dl.book.chapterlist"` 后能过 ALTCHA，但最终返回 `403 滑动验证`（滑块页，5650 字节），原生 FlareSolverr-Go 不会自动拖这个滑块。因此本项目不依赖 FlareSolverr-Go，直接用 Playwright 驱动系统 Chromium，并内置滑块拖拽。

查看目录（只解析 URL，不抓正文）：

```bash
node scrape.js 141896 --list
```

抓前 2 章做演示：

```bash
node scrape.js 141896 --limit 2
```

抓整本书（默认章节间隔约 800ms）：

```bash
node scrape.js 141896
```

从第 3 章开始抓 5 章，间隔 1200ms：

```bash
node scrape.js 141896 --start 3 --limit 5 --delay 1200
```

显示浏览器窗口观察自动验证过程：

```bash
node scrape.js 141896 --limit 2 --headed
```

指定浏览器：

```bash
node scrape.js 141896 --channel msedge
```

所有选项见 `node scrape.js --help`。

## 四、输出

默认输出到 `banxia-scraper/output/<bookId>/`：

- `0001_第1章 EX级天赋，时代结算.txt` 等：每章一个纯文本文件（标题 + 正文段落）
- `book.txt`：本次抓取章节的合并文本
- `chapters.json`：结构化数据，含 `index`、`title`、`url`、`paragraphs`、`text`

## 五、关键实现位置

- `launchBrowser()` / `buildUserAgent()`：启动本机 Chrome/Chromium/Edge；Linux 自动检测 `/usr/bin/chromium` 等路径并加 `--no-sandbox --disable-dev-shm-usage --disable-gpu`；按当前操作系统生成对应平台 UA（Linux 为 `X11; Linux x86_64`），避免 `HeadlessChrome` 标识。
- `installBrowserProfile()`：`addInitScript` 屏蔽 `navigator.webdriver`、`window.__playwright`、`window.__pw_manual` 等自动化标记，让章节页自己的正文解密脚本正常工作。
- `solveSliderIfPresent()`：检测 `#slider .handler`，用真实鼠标事件拖到轨道右端，触发站点的滑块校验与刷新。
- `gotoAndWait()` / `waitForReady()`：`goto` 后轮询标题和 DOM；遇到 `Verification` 时等待页面内 ALTCHA 自动计算、POST、刷新；遇到 `滑动验证` 时调用滑块拖拽；最多 90 秒。
- `getRawCatalog()`：在已通过验证的页面里 `fetch` 目录原始 HTML；若通行证过期拿到 403 验证页，则重新导航触发自动验证后重试。
- `decodeCatalog()`：在 `vm` 假 DOM 中运行目录页混淆脚本，捕获解密出的章节 URL；沙箱提供 `atob` / `btoa` 以兼容站点当前版本的脚本。
- `loadChapter()`：等待 `#rtext` 中解密后的正文出现，提取标题和正文段落。

## 六、注意

- 仅用于个人学习/阅读，请遵守目标站点的服务条款和 robots 规则，不要高频请求或公开转载抓取内容。
- 默认 800ms 章节间隔比较保守，可按需调大 `--delay`。
- 站点若调整验证组件或混淆方式，脚本可能需要相应更新；先跑 `--list` 可快速确认目录解析是否正常。
