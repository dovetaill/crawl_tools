# AIO Proxy 参考手册（edge + flaresolverr）

## 1. 概览与能力边界

本项目提供一个最小化可运维的代理入口：

- 公网入口：`edge`（`nginx:alpine`）
- 核心服务：`flaresolverr`（`flaresolverr/flaresolverr:latest`）
- 认证方式：BasicAuth（bcrypt htpasswd）
- 编排方式：单一 `docker-compose.yml`

能力边界：

- 仅包含 `edge + flaresolverr` 两个服务。
- 仅维护一套单文件编排，不含多文件叠加编排。
- 安装脚本支持“双模式”：
  - 无参数：进入菜单式交互控制台。
  - 传参数：执行命令行安装流程（适合自动化）。

---

## 2. 架构与组件说明

```text
Internet --> edge (BasicAuth, :8081) --> flaresolverr (:8191)
```

组件说明：

- `edge`：对外暴露端口，处理 BasicAuth，反向代理到 `flaresolverr`。
- `flaresolverr`：处理目标站点请求。
- `backend` 网络：由 Compose 创建，名称 `aio-proxy-net`，类型 `bridge`。

---

## 3. 快速安装（交互 / 非交互）

### 3.1 前置条件

- Linux 系统，当前原生支持这些包管理器族：
  - `apt`
  - `dnf`
  - `yum`
  - `zypper`
  - `pacman`
  - `apk`
- 使用 `root`，或当前用户具备 `sudo` 能力。
- 已克隆本仓库并进入目录：`/home/wwwroot/crawl_tools`。

说明：

- Linux 原生支持：`apt` / `dnf` / `yum` / `zypper` / `pacman` / `apk`
- `Windows` 当前不在支持范围内。
- `macOS` 当前不支持原生安装；脚本会做环境检测并给出提示，然后退出。若必须在 macOS 使用，请自行准备 Docker Desktop 并手动部署。
- macOS 仅做环境检测与提示，不执行原生安装流程。

### 3.2 菜单模式（推荐）

```bash
cd /home/wwwroot/crawl_tools
chmod +x install.sh install_docker.sh
sudo ./install.sh
```

无参数会进入交互式管理菜单，可执行：

- 查看当前配置（用户名、端口、安装状态、服务状态）
- 全新安装 / 重装
- 修改账号密码
- 修改对外端口
- 启动 / 停止 / 重启 / 查看状态 / 查看日志
- 卸载删除服务

说明：

- 密码以哈希存储，菜单不会显示明文密码。
- Docker 安装/更新确认会进入 yes/no 选择菜单。
- 在“全新安装 / 重装”中，用户名、密码、端口留空会自动随机生成。
- 安装完成后会输出本次实际账号、密码、端口，便于立即记录。

### 3.3 参数模式（适合自动化）

传参时会走 CLI 安装流程，必须提供：
`<FLARE_USER> <FLARE_PASS> <FLARE_PORT>`

交互确认 Docker（未安装默认安装，已安装默认不更新）：

```bash
sudo ./install.sh admin 'StrongPass123' 36584
```

按默认策略执行（未安装则安装，已安装则不更新）：

```bash
sudo ./install.sh --yes admin 'StrongPass123' 36584
```

强制更新 Docker：

```bash
sudo ./install.sh --yes --update-docker admin 'StrongPass123' 36584
```

### 3.4 远程拉取脚本执行（可选）

新手极简模式（推荐）：

```bash
curl -fsSL "https://raw.githubusercontent.com/dovetaill/crawl_tools/refs/heads/master/install.sh" | sudo bash -s -- --quick
```

说明：

- `--quick` 会自动生成账号/密码/端口。
- 若随机端口被占用，会在安装前自动重试随机端口。

管道无参数模式（自动回退 quick）：

```bash
curl -fsSL "https://raw.githubusercontent.com/dovetaill/crawl_tools/refs/heads/master/install.sh" | sudo bash
```

说明：

- 在无交互输入的管道场景中，无参数会自动进入 quick 逻辑。
- 同样会执行端口占用检测与自动重试随机端口。

参数模式（示例：指定账号密码端口）：

```bash
curl -fsSL "https://raw.githubusercontent.com/dovetaill/crawl_tools/refs/heads/master/install.sh" | sudo bash -s -- --yes admin "StrongPass123" 36584
```

说明：

- 指定端口会在安装前执行占用检测。
- 端口已占用时会直接报错并终止安装（不会静默覆盖）。

如需进入完整菜单交互，请先下载到本地再执行：

```bash
curl -fsSL "https://raw.githubusercontent.com/dovetaill/crawl_tools/refs/heads/master/install.sh" -o /tmp/install.sh && sudo bash /tmp/install.sh
```

---

## 4. 参数与默认值说明

### 4.1 `install.sh` 参数

```bash
install.sh [--yes] [--update-docker] <FLARE_USER> <FLARE_PASS> <FLARE_PORT>
```

```bash
install.sh --quick
```

```bash
install.sh
```

无参数时进入菜单式交互控制台。

参数说明：

- `--quick`：一键快速安装（自动生成账号/密码/端口，非交互）。
- `--yes`：非交互模式，采用默认决策。
- `--update-docker`：强制执行 Docker 更新。
- `FLARE_USER`：BasicAuth 用户名。
- `FLARE_PASS`：BasicAuth 密码。
- `FLARE_PORT`：对外访问端口（映射到 `edge:8081`）。

端口校验策略：

- quick / 一键模式：安装前检测占用，冲突时自动重试随机端口。
- 手动输入模式：安装前检测占用，冲突时提示更换（菜单）或直接失败（CLI 参数模式）。

### 4.2 默认值（脚本生成）

- 安装目录：`/opt/aio-proxy`
- 默认时区：自动继承当前机器时区（检测失败回退 `UTC`）
- 容器内部端口：`8191`
- Compose 网络名：`aio-proxy-net`

### 4.3 帮助命令

```bash
bash install.sh --help
bash install_docker.sh --help
```

---

## 5. 交互说明（菜单 + yes/no）

### 5.1 主菜单（无参数进入）

```bash
sudo ./install.sh
```

菜单项包含：

- 查看当前配置
- 全新安装 / 重装
- 修改账号密码
- 修改对外端口
- 启动 / 停止 / 重启
- 状态页 / 查看日志
- 卸载删除服务

主菜单交互支持：

- `0-10`：输入对应序号执行操作
- `0`：退出控制台

状态页操作：

- `1`：刷新当前状态快照
- `2`：启动服务
- `3`：停止服务
- `4`：重启服务
- `5`：进入日志跟随
- `0`：返回主菜单

安装输入规则：

- 用户名：可直接输入；留空自动随机生成。
- 密码：可见输入；留空自动随机生成。
- 端口：可直接输入；留空自动随机生成。

### 5.2 yes/no 确认菜单（Docker 安装/更新）

Docker 检测阶段的确认菜单统一为数字输入：

- `1`：表示 `yes`
- `2`：表示 `no`
- `q`：退出安装

---

## 6. 日常运维

安装完成后，进入工作目录：

```bash
cd /opt/aio-proxy
```

常用命令：

```bash
./manage.sh
./manage.sh start
./manage.sh stop
./manage.sh restart
./manage.sh ps
./manage.sh logs
```

`./manage.sh` 无参数会进入与 `install.sh` 相同的交互控制台，便于后续维护（含卸载删除）。

修改 BasicAuth：

```bash
./manage.sh set-credentials NEW_USER NEW_PASS
```

卸载删除：

```bash
./manage.sh uninstall
```

修改对外端口：

```bash
sed -i 's/^FLARE_PUBLIC_PORT=.*/FLARE_PUBLIC_PORT=36585/' .env
./manage.sh restart
```

---

## 7. 验证与联调命令

### 7.1 容器状态与日志

```bash
cd /opt/aio-proxy
docker compose -f docker-compose.yml ps
docker compose -f docker-compose.yml logs --tail=200
```

### 7.2 API 可用性验证

```bash
curl --user "USER:PASS" \
  -H "Content-Type: application/json" \
  -d '{"cmd":"request.get","url":"https://example.com","maxTimeout":20000}' \
  http://<SERVER_IP>:<FLARE_PORT>/v1
```

预期：返回 JSON，包含 `status` 与 `solution` 等字段。

### 7.3 配置与产物检查

```bash
ls -la /opt/aio-proxy
cat /opt/aio-proxy/.env
```

---

## 8. Docker 安装与更新策略说明

`install.sh` 的 Docker 处理策略：

- 若同目录存在 `install_docker.sh`：优先调用外部安装器。
- 若不存在：自动回退到 `install.sh` 内置 Docker 安装流程（单脚本模式可直接运行）。
- Linux 下会按包管理器族自动分流：
  - `apt`：Docker 官方 APT 仓库
  - `dnf` / `yum`：Docker 官方 RPM 仓库
  - `zypper` / `pacman` / `apk`：优先使用发行版原生 Docker 包
- `macOS` 只做检测与提示，不执行原生安装。

可单独调用：

```bash
sudo ./install_docker.sh --action install
sudo ./install_docker.sh --action update
sudo ./install_docker.sh --action update --yes
```

---

## 9. 常见问题与排查

### 9.1 401 Unauthorized

原因：BasicAuth 用户名或密码不匹配。

处理：

```bash
cd /opt/aio-proxy
./manage.sh set-credentials NEW_USER NEW_PASS
```

### 9.2 端口占用导致启动失败

定位占用：

```bash
ss -ltnp | grep ':36584' || true
```

处理：修改 `.env` 中 `FLARE_PUBLIC_PORT` 后重启。

### 9.3 `docker compose` 不可用

定位：

```bash
docker compose version
```

处理：

```bash
sudo ./install_docker.sh --action update
```

### 9.4 菜单显示异常

原因：终端不支持 `tput` 或非 TTY 场景。

处理：脚本会自动回退到数字输入；参数模式也可直接使用 `--yes`。

### 9.5 `[install] 未找到 Docker 安装器`

原因：`install.sh` 与 `install_docker.sh` 不在同一目录。

处理：新版本会自动回退到内置安装流程，通常可忽略该提示；也可将两个脚本放在同目录以使用外部安装器。

---

## 10. 卸载与清理

```bash
cd /opt/aio-proxy
./manage.sh stop || true
docker compose -f docker-compose.yml down -v || true
rm -rf /opt/aio-proxy
```

如需清理网络（确认无其他项目使用）：

```bash
docker network rm aio-proxy-net 2>/dev/null || true
```

---

## 11. 文件结构

```text
/opt/aio-proxy
├─ docker-compose.yml
├─ .env
├─ manage.sh
└─ nginx/
   ├─ nginx.conf
   └─ htpasswd_flaresolverr
```

---

## 12. 版本变更记录

- `2026-03-08`
- 安装流程收敛为 `edge + flaresolverr`。
- 文档改为参考手册结构。
- 新增 `install.sh` 无参数菜单模式，可直接查看/修改配置与管理服务。
- Docker 安装策略支持交互确认与参数覆盖（`--yes` / `--update-docker`）。
- 菜单与交互确认统一为数字输入，兼容低能力终端与移动端 SSH。


---

## 13. 独立部署 FlareSolverr-Go（低配 VPS）

此部署模块使用上游 [Rorqualx/FlareSolverr-Go](https://github.com/Rorqualx/flaresolverr-go)，与仓库现有 `install.sh` / `install_docker.sh` 的 AIO Docker 部署相互独立，不修改现有安装流程。

### 13.1 设计与适用范围

- 上游版本固定为 `v0.11.1`，安装时下载官方 Linux AMD64 / ARM64 release 二进制并校验 SHA256。
- 支持 Debian 12/13（AMD64、ARM64）和 Ubuntu 22.04/24.04（AMD64）。
- 原生 systemd 服务，不运行 Docker。
- Chromium + Xvfb；即使 `HEADLESS=true` 也保留 Xvfb，供上游的第二阶段挑战处理流程使用。
- Nginx BasicAuth 作为公网认证层；应用 API 只监听 `127.0.0.1:8191`。
- 公网默认 TCP `52783`，可修改为 `49152-65535` 范围内的高位端口。
- 保持原版 FlareSolverr `/v1` API 格式，爬虫客户端无需更改调用协议。

### 13.2 1C1G 默认配置

安装器使用以下资源与缓存配置，避免直接采用上游较大的默认浏览器池：

| 配置 | 默认值 |
|---|---:|
| `BROWSER_POOL_SIZE` | `1` |
| `MAX_SESSIONS` | `1` |
| `MAX_MEMORY_MB` | `600` |
| systemd `MemoryHigh` | `700M` |
| systemd `MemoryMax` | `850M` |
| `CLEARANCE_CACHE_ENABLED` | `true` |
| `CLEARANCE_TTL` | `25m` |
| `PROXY_STRATEGY` | `sticky-domain` |
| `MAX_TIMEOUT` | `300s` |

单浏览器池优先保证常驻浏览器复用，减少重复启动成本；Clearance 缓存用于在有效期内复用域名对应的 `cf_clearance` 和 User-Agent。首次挑战是否能在 5–10 秒内完成取决于目标站、出口 IP、网络和挑战类型，不作固定耗时保证。1C1G 节点建议先按单任务方式压测。

### 13.3 一键安装

当前功能分支尚未合并时，使用以下地址：

```bash
curl -fsSL https://raw.githubusercontent.com/dovetaill/crawl_tools/feature/flaresolverr-go/install_flaresolverr_go.sh -o /tmp/install_flaresolverr_go.sh
sudo bash /tmp/install_flaresolverr_go.sh niuniu 52783
```

安装时会隐藏输入 API 密码并要求确认。每台 VPS 输入相同的用户名、密码和端口，即可统一爬虫端配置。密码不放在命令行参数中。

安装完成后会执行：
1. 下载并校验 FlareSolverr-Go release 二进制。
2. 安装 Chromium/Chrome、Xvfb、Nginx 和认证工具。
3. 创建独立系统用户、systemd 服务和资源限制。
4. 配置 Nginx BasicAuth 与反向代理。
5. 等待浏览器池和内部 API 就绪。
6. 验证未认证请求为 HTTP 401、正确认证为 HTTP 200。
7. 自动检测公网 IPv4，输出带协议、账号、密码、IP、端口和 `/v1` 路径的 API URL。

节点信息同时保存至 `/root/flaresolverr-go-node.txt`，权限为 600。

### 13.4 API 地址与外网访问

地址格式：

```text
http://用户名:URL编码后的密码@公网IP:52783/v1
```

如果客户端不支持 URL 中的账号密码，可使用：

- API URL：`http://公网IP:52783/v1`
- HTTP BasicAuth 用户名：安装时设置的用户名
- HTTP BasicAuth 密码：安装时设置的密码

Nginx 监听 `0.0.0.0:52783`。要从外网访问，还必须在 VPS 系统防火墙和云厂商安全组放行 TCP 52783。建议只允许爬虫服务器出口 IP：

```bash
sudo ufw allow from <CRAWLER_PUBLIC_IP> to any port 52783 proto tcp
```

不要开放内部端口 8191。HTTP BasicAuth 本身不加密传输，生产环境建议通过 HTTPS 或 VPN 访问，并限制来源 IP。

### 13.5 管理与运维

安装后提供 `flaresolverr-go.sh`：

```bash
sudo flaresolverr-go.sh status
sudo flaresolverr-go.sh start
sudo flaresolverr-go.sh stop
sudo flaresolverr-go.sh restart
sudo flaresolverr-go.sh logs
sudo flaresolverr-go.sh show-url
sudo flaresolverr-go.sh test
sudo flaresolverr-go.sh test-target
sudo flaresolverr-go.sh test-target 'https://czbooks.net/n/s6kfa8/s6og98fd?chapterNumber=12' 120000
sudo flaresolverr-go.sh set-port 53821
sudo flaresolverr-go.sh set-credentials
sudo flaresolverr-go.sh update
sudo flaresolverr-go.sh refresh-scripts
sudo flaresolverr-go.sh uninstall
```

- `test`：验证认证和 `https://example.com` 的 API 请求。
- `test-target`：测试指定目标，默认测试 czbooks 页面；第二个参数是 FlareSolverr `maxTimeout`（毫秒，最大 300000）。
- 测试输出客户端耗时、求解器耗时、目标 HTTP 状态和 Cookie 名称，不输出 Cookie 值。
- `set-port`：修改 Nginx 公网监听端口；需要同步调整系统防火墙和云安全组。
- `set-credentials`：交互式修改用户名/密码，密码不回显。
- `update`：下载并校验固定版本的上游二进制，保留现有账号、端口和环境配置。
- `refresh-scripts`：刷新本地安装器和管理脚本。
- `uninstall`：只删除 FlareSolverr-Go 自身文件、服务和 Nginx 配置；保留 Nginx、Chromium、Xvfb 软件包及其他站点。

### 13.6 日志与排错

```bash
sudo systemctl status flaresolverr-go --no-pager
sudo journalctl -u flaresolverr-go -n 150 --no-pager
sudo tail -n 100 /var/log/nginx/flaresolverr-go-error.log
sudo ss -lntp | grep -E '8191|52783'
```

若挑战失败，先使用 `test-target` 在单任务状态下复现；不要仅通过无限增加 HTTP 客户端超时来判断求解成功。检查服务日志、目标 HTTP 状态、出口 IP 和目标站的挑战类型。
