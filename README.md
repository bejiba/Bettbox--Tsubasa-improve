# Bettbox × tsubasa-tun 使用与部署指南

## 客户端安装（Bettbox 内核仅限于win端）

将下载的 `.zip` 压缩包解压后，把全部文件复制到 **Bettbox** 安装目录下覆盖替换原本内核即可。

---

## 一、服务端部署（`install-tsubasa-server.sh`）

### 1. 交互式一键安装

```bash
curl -fsSLO https://raw.githubusercontent.com/bejiba/Bettbox--Tsubasa-improve/refs/heads/main/install-tsubasa-server.sh && sudo bash install-tsubasa-server.sh
```

### 2. 非交互式部署示例

```bash
sudo NONINTERACTIVE=1 \
  PORT=15300 \
  PASSWORD='你的强密码' \
  STREAMS=true \
  OBFS=true \
  FEC=true \
  HARQ=true \
  TRANSPORT=udp \
  OPEN_UFW=true \
  bash install-tsubasa-server.sh
```

### 3. 卸载

```bash
# 保留 /etc/tsubasa 配置目录与源码
sudo bash install-tsubasa-server.sh --uninstall

# 完全卸载（同时删除配置目录与源码）
sudo PURGE=1 bash install-tsubasa-server.sh --uninstall
```

### 4. 脚本行为说明

* **自动编译**：由于 `tsubasa v1.310.34` 未提供预编译 Release 附件，脚本会自动检测或安装 `Go 1.27.5`（要求 `>= 1.27.3`），并从源码静态编译 `tsubasa-tun`。
* **自动配置与服务注册**：脚本会自动生成以下文件：
  * `/etc/tsubasa/exit.toml`：服务端主配置文件
  * `/etc/tsubasa/tun.env`：权限为 `chmod 600`，用于安全存放 `TSUBASA_PASSWORD`
  * `/etc/systemd/system/tsubasa-tun.service`：systemd 服务单元（已关闭 `ProtectKernelTunables` 以支持 `gateway = true`）
  * `/etc/tsubasa/bettbox-node.yaml`：在安装末尾生成，可直接复制到客户端配置中
* **防火墙放行**：若系统已启用 `ufw`，脚本会自动放行对应的 UDP 端口。

> [!IMPORTANT]
> 云服务器（如 AWS、阿里云、腾讯云、Oracle 等）仍需在**云厂商控制台的安全组 / 防火墙**中手动放行对应的 UDP 端口（默认 `15300`）。

---

## 二、BettboxCore（`type: tsubasa-tun`）参数说明

### 1. 必填与必须和服务端一致的参数

| 参数 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `server` / `port` | **必填** | 服务端 IP/域名与 UDP 端口；多机故障切换可改用 `servers: ["ip1:port", "ip2:port"]` |
| `password` | **必填** | 共享 PSK，须与服务端 `/etc/tsubasa/tun.env` 中的 `TSUBASA_PASSWORD` 完全一致 |
| `udp` | `false` | 需显式设为 `true`，否则不转发 UDP / DNS / QUIC 流量 |
| `transport` | `udp` | 可选 `udp` / `faketcp` / `auto`，须与服务端一致；TUN 模式下推荐 `udp` |
| `obfs` | `true` | 外层混淆，两端须同开或同关；与 `look` 互斥 |
| `look` / `look-name` | 空 | 可选 `quic`（替代 `obfs`）；启用时两端 `obfs` 须为 `false`，且客户端必填 `look-name`（SNI） |
| `fec` | `true` | 前向纠错，两端须同开或同关 |
| `harq` | `true` | 仅在两端同时开启 `fec` 与 `harq` 时生效 |

### 2. 传输模式参数

| 参数 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `streams` | 自动探测 | 推荐显式设为 `true`（对应服务端 `streams = true`），无需配置 `ip` / `ipv6` |
| `ip` / `ipv6` | 仅 L3 模式 | 当 `streams: false` 时必填 `ip`（如 `"10.9.0.2/24"`），可选 `ipv6`（如 `"fd09::2/64"`） |
| `ip-stack.mode` | `auto` | 仅 L3 模式有效；当前 Lite Windows 包不含 `with_gvisor`，仅支持 `auto` 或 `mips` |

### 3. 尺寸与调优参数（通常与脚本默认一致）

| 参数 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `mtu` | `1380` | 对应服务端 `tun-mtu`，建议保持一致避免分片 |
| `max-wire` | `1452` | 对应服务端 `mtu`（外层报文中位/上限） |
| `window` / `policy` | `auto` / `auto` | 窗口与调度策略，建议保持 `auto` |
| `fec-gen` / `fec-min` / `fec-max` / `fec-target` | `16` / `0` / `0` / `0.001` | FEC 分组与目标丢包率 |
| `obfs-prefix` | `none` | 可选 `none` / `tls`（对端均可解码，不强求一致） |
| `paths` | `1` | 仅在 `transport: udp` 下支持多路径 |
| `reorder` / `reorder-hold` / `reorder-depth` | `true` / `0` / `0` | 乱序重组（`0` 使用默认 `40ms` / `256`） |
| `keepalive` / `handshake-timeout` | `15s` / `15s` | 保活间隔（`0` 为关闭）与握手超时 |
| `calibrate` / `pmtu` / `hop` | `true` / `true` / `0` | 链路校准、PMTU 探测与端口跳跃（`0` 为关闭） |
| `cc` / `verbose` | `false` / `false` | `cc` 为实验性拥塞控制（多客户端服务端不对出口限速）；`verbose` 开启调试日志 |
| `remote-dns-resolve` / `dns` | 可选 | 远端 DNS 解析；另支持 `interface-name`、`routing-mark`、`ip-version`、`dialer-proxy` |

### 4. 注意事项

> [!WARNING]
> * **`failover` 已废弃**：`tsubasa v1.310.x` 移除了该选项，YAML 中填写仅做兼容忽略并输出警告。
> * **`faketcp` / `auto` 限制**：`v1.310.34` 的 raw socket 路径未透传 `dialer.Control`，桌面端 TUN 模式强烈建议使用 `udp`。

### 5. 客户端配置示例（Streams 默认模式）

```yaml
proxies:
  - name: "tsubasa-ubuntu"
    type: tsubasa-tun
    server: YOUR_SERVER_IP
    port: 15300
    password: "YOUR_PASSWORD"
    udp: true
    transport: udp
    streams: true
    obfs: true
    obfs-prefix: none
    fec: true
    fec-gen: 16
    fec-min: 0
    fec-target: 0.001
    harq: true
    mtu: 1380
    max-wire: 1452
    window: auto
    policy: auto
    reorder: true
    keepalive: 15s
    handshake-timeout: 15s

proxy-groups:
  - name: "Proxy"
    type: select
    proxies:
      - "tsubasa-ubuntu"
      - DIRECT
```
