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

## 13. ObscuraSolverr 原生部署（低内存 VPS）

除原有 Docker + FlareSolverr 方案外，新增 ObscuraSolverr 原生部署模块。该模块与原来的 `install.sh` 相互独立，不会覆盖或改变已有 FlareSolverr 部署。

### 13.1 架构

```text
Crawler
  |
  | HTTP + BasicAuth
  v
Nginx :52783
  |  bcrypt htpasswd authentication
  v
127.0.0.1:8191
  |
  v
ObscuraSolverr (no-render-stealth, systemd)
```

- ObscuraSolverr：固定使用上游 `Rhevin/obscura-solverr v1.2.0` 的预编译 `no-render-stealth` 二进制。
- 支持架构：Linux `x86_64/amd64`、`aarch64/arm64`。
- 运行方式：原生二进制 + systemd，不依赖 Docker。
- 对外端口：默认统一为高位端口 `52783`，便于多台 VPS 使用相同端口。
- 内部 API：仅监听 `127.0.0.1:8191`，不直接暴露到公网。
- 入口认证：Nginx BasicAuth，服务器端使用 bcrypt 哈希保存密码。
- 资源限制：systemd 设置 `CPUQuota=100%`、`MemoryHigh=640M`、`MemoryMax=768M`，适合 1C1G 节点作为起始配置。

如果某台 VPS 的 `52783/tcp` 已被占用，请先选择一个其他的 `49152-65535` 高位端口，再在所有节点统一使用该端口；安装器不会在各节点分别随机端口，以免代理池配置不一致。

### 13.2 安装

在仓库目录执行：

```bash
chmod +x install_obscura_api.sh manage_obscura_api.sh
sudo bash ./install_obscura_api.sh niuniu
```

未提供密码时，安装器会以不回显的方式交互输入并要求确认。多台 VPS 请使用相同用户名、密码和端口。

非交互安装示例：

```bash
sudo bash ./install_obscura_api.sh niuniu 'YOUR_SHARED_PASSWORD' 52783
```

注意：将密码作为命令行参数可能进入 Shell 历史或短暂出现在进程参数中；手动部署优先使用交互密码输入。

远程下载执行：

```bash
# PR 尚未合并时，必须从功能分支下载；合并 master 后再改用 master
curl -fsSL https://raw.githubusercontent.com/dovetaill/crawl_tools/feature/obscura-solverr/install_obscura_api.sh -o /tmp/install_obscura_api.sh
sudo bash /tmp/install_obscura_api.sh niuniu
```

### 13.3 API 调用

入口地址：

```text
http://<VPS_IP>:52783/v1
```

FlareSolverr API 示例：

```bash
curl -u 'niuniu:YOUR_PASSWORD' \\
  -H 'Content-Type: application/json' \\
  -X POST \\
  -d '{"cmd":"request.get","url":"https://example.com","maxTimeout":120000}' \\
  http://<VPS_IP>:52783/v1
```

健康检查同样受 BasicAuth 保护：

```bash
curl -u 'niuniu:YOUR_PASSWORD' http://<VPS_IP>:52783/health
```

当前上游 API 能力边界：

- 支持：`request.get`、`sessions.create`、`sessions.destroy`、`sessions.list`。
- 暂不支持：`request.post`。
- `request.get` 的 `maxTimeout` 最大为 300000ms；Nginx 反代读取超时设置为 310 秒。

### 13.4 安装完成后输出节点地址

安装成功后会自动检测 VPS 公网 IPv4，并输出可复制的 API URL，格式为：

```text
http://用户名:URL编码后的密码@公网IP:52783/v1
```

同一份节点信息还会以 root-only 权限保存到：

```text
/root/obscura-solverr-node.txt
```

如果公网 IP 检测失败，输出会显示 `<PUBLIC_IP>`，请手动替换。密码中包含 `@`、`:`、`/` 等特殊字符时会进行 URL 编码。

注意：这是带 BasicAuth 的 **FlareSolverr API 地址**，不是普通 HTTP CONNECT 正向代理地址。部分客户端不接受 URL userinfo，此时在客户端分别填写 API URL、用户名和密码。

### 13.5 管理运维命令

安装后提供以下命令（均可用 `sudo` 执行）：

```bash
sudo obscura-solverr.sh status
sudo obscura-solverr.sh start
sudo obscura-solverr.sh stop
sudo obscura-solverr.sh restart
sudo obscura-solverr.sh logs
sudo obscura-solverr.sh show-url
sudo obscura-solverr.sh test
sudo obscura-solverr.sh test-cloudflare
sudo obscura-solverr.sh set-port 52783
sudo obscura-solverr.sh set-credentials
sudo obscura-solverr.sh update
sudo obscura-solverr.sh uninstall
```

兼容旧命令：`sudo obscura-solverr-manage status`。

- `show-url`：安全提示输入密码，然后重新生成并显示带公网 IP、端口和认证信息的 API URL。
- `test`：检查未认证是否为 401、认证健康检查是否为 200，再执行 `request.get https://example.com`。
- `test-cloudflare`：对 `https://nowsecure.nl` 执行挑战测试，默认 `maxTimeout=180000ms`；可用第二个参数覆盖，例如 `test-cloudflare https://nowsecure.nl 240000`。该站点结果受目标站防护和出口 IP 信誉影响。
- `set-credentials`：交互输入新密码，不回显；可选在命令后指定新用户名。
- `set-port`：修改公网监听端口，范围为 49152-65535，并检查端口冲突。
- `update`：重新运行本机保存的安装器，重装当前固定且经过 SHA256 校验的 v1.2.0；按提示输入现有密码。

### 13.6 外网访问与防火墙

Nginx 绑定 `0.0.0.0:52783`，支持从外网访问。还必须同时满足：

1. VPS 服务商安全组/云防火墙放行 TCP 52783。
2. 操作系统本机防火墙放行 TCP 52783。
3. 不要开放内部端口 8191，它只应监听 `127.0.0.1`。

如果使用 UFW，建议只允许爬虫服务器的公网出口 IP：

```bash
sudo ufw allow from <CRAWLER_PUBLIC_IP> to any port 52783 proto tcp
```

临时测试时如确实需要向所有来源开放：

```bash
sudo ufw allow 52783/tcp
```

### 13.7 自测命令

本机健康检查（未认证应返回 401）：

```bash
curl -sS -o /dev/null -w '%{http_code}\\n' http://127.0.0.1:52783/health
```

认证健康检查（会提示输入密码，应返回 200）：

```bash
curl -i -u niuniu http://127.0.0.1:52783/health
```

API 功能测试：

```bash
curl -sS --max-time 90 -u niuniu \\
  -H 'Content-Type: application/json' \\
  -d '{"cmd":"request.get","url":"https://example.com","maxTimeout":30000}' \\
  http://127.0.0.1:52783/v1
```

Cloudflare 挑战通常需要约 50 秒，不要使用 30000ms。建议爬虫 API 请求体设置 `"maxTimeout":180000`，HTTP 客户端自身超时至少设为 240 秒；ObscuraSolverr 的 API 上限为 300000ms，Nginx 反代超时为 310 秒。

```bash
sudo obscura-solverr.sh test-cloudflare
# 可自定义预算（毫秒）
sudo obscura-solverr.sh test-cloudflare https://nowsecure.nl 240000
```

v1.2.0 的 HTTP API 服务端按顺序处理请求。1C1G 节点建议每台同时只投递 1 个求解任务；需要并发时把任务分散到多台 VPS，避免请求排队后被爬虫客户端提前判超时。

普通网页连通性测试仍可执行 `sudo obscura-solverr.sh test`。

### 13.8 安全说明

BasicAuth 的密码文件使用 bcrypt 哈希保存，但 **HTTP BasicAuth 本身不加密网络传输**。如果 API 通过公网调用，建议至少在 VPS 防火墙和云厂商安全组中仅允许爬虫出口 IP 访问该端口；也可以通过 VPN 或带有效证书的 HTTPS 反向代理访问。不要直接开放内部 `8191` 端口。

### 13.9 常见问题：认证后 HTTP 500

如果安装器报 `Authenticated health check failed: HTTP 500`，先检查 Nginx 错误日志：

```bash
sudo tail -n 60 /var/log/nginx/obscura-solverr-error.log
```

若看到 Nginx 无法读取 `/etc/obscura-solverr/htpasswd`（Permission denied），通常是密码文件的上级目录没有授予 Nginx Worker 遍历权限。修复：

```bash
NGINX_USER="$(nginx -T 2>/dev/null | awk '$1=="user"{gsub(/;/,"",$2);print $2;exit}')"
if [ -z "$NGINX_USER" ]; then
  NGINX_USER="$(ps -eo user=,comm= | awk '$2=="nginx" && $1!="root"{print $1;exit}')"
fi
NGINX_USER=${NGINX_USER:-www-data}
NGINX_GROUP="$(id -gn "$NGINX_USER")"
sudo chown root:"$NGINX_GROUP" /etc/obscura-solverr
sudo chmod 0750 /etc/obscura-solverr
sudo chown root:"$NGINX_GROUP" /etc/obscura-solverr/htpasswd
sudo chmod 0640 /etc/obscura-solverr/htpasswd
sudo nginx -t && sudo systemctl reload nginx
```

之后重试认证健康检查。新安装器已修正此目录权限设置；已安装节点执行上述修复即可，不需要重新安装。

### 13.10 测试

安装器完成后，先在 VPS 本机检查服务和认证：

```bash
sudo systemctl status obscura-solverr --no-pager
sudo ss -lntp | grep 52783

# 未认证应返回 401
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:52783/health

# 输入密码后应返回 200
curl -i -u niuniu http://127.0.0.1:52783/health
```

再测试 FlareSolverr API 和 Cloudflare challenge：

```bash
curl -sS --max-time 320 -u niuniu \\
  -H 'Content-Type: application/json' \\
  -d '{"cmd":"request.get","url":"https://nowsecure.nl","maxTimeout":120000}' \\
  http://127.0.0.1:52783/v1
```

成功时应看到 JSON 中 `status: "ok"`，并在 `solution.cookies` 中看到非空的 `cf_clearance`。如果没有安装 jq，可直接查看原始 JSON。

实时日志：

```bash
sudo journalctl -u obscura-solverr -f
sudo tail -f /var/log/nginx/obscura-solverr-error.log
```

从其他机器访问前，还需要在 VPS 防火墙和云厂商安全组中放行 TCP 52783；建议只允许爬虫出口 IP。

