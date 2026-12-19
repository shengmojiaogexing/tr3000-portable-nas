# TR3000 全场景自愈看门狗

> 面向 7×24 运行、无人值守的 TR3000 便携 NAS：当 WAN、WiFi、EasyTier、关键服务、温度、内存或系统负载异常时自动恢复；并支持每天凌晨定时重启，避免长期运行后的射频/PHY/内核状态劣化。

- 脚本：`router/tr3000-net-watchdog.sh` → 路由器 `/usr/bin/tr3000-net-watchdog.sh`
- 服务：`router/tr3000-net-watchdog.init` → 路由器 `/etc/init.d/tr3000-net-watchdog`
- 日志：`/root/tr3000-netwatch.log`
- 开机快照：`/root/tr3000-boot-*.log`（保留最近 6 份）
- 状态：`/usr/bin/tr3000-net-watchdog.sh --status`

## 一、安装

```sh
# 在电脑端上传（把 <TR3000_IP> 换成路由器地址）
scp router/tr3000-net-watchdog.sh  root@<TR3000_IP>:/usr/bin/tr3000-net-watchdog.sh
scp router/tr3000-net-watchdog.init root@<TR3000_IP>:/etc/init.d/tr3000-net-watchdog

# 在路由器上启用
ssh root@<TR3000_IP>
chmod 755 /usr/bin/tr3000-net-watchdog.sh /etc/init.d/tr3000-net-watchdog
sh -n /usr/bin/tr3000-net-watchdog.sh          # 语法检查
/usr/bin/tr3000-net-watchdog.sh --status       # 先看当前健康状态
/etc/init.d/tr3000-net-watchdog enable
/etc/init.d/tr3000-net-watchdog start
/etc/init.d/tr3000-net-watchdog running && echo WATCHDOG_OK
```

> 脚本不操作 `/dev/watchdog`；系统原有的 `mtk-wdt` 硬件看门狗（procd 喂狗）保持不动。

## 二、默认值与环境变量

脚本默认适配仓库示例拓扑：`wan=eth0`、`lan=br-lan`、EasyTier 对端 `10.126.126.253`、每日 04:30 定时重启。部署时如与你的环境不同，改脚本顶部默认值，或用环境变量覆盖（OpenWrt 可在 `/etc/init.d/tr3000-net-watchdog` 里 `procd_set_param env`）：

| 变量 | 默认 | 说明 |
|---|---|---|
| `NETWATCH_WAN_IF` | `eth0` | WAN 网卡 |
| `NETWATCH_LAN_IF` | `br-lan` | LAN 网桥 |
| `NETWATCH_LAN_IP` | 自动获取 | LAN 应持有的 IPv4；留空自动读 `br-lan` |
| `NETWATCH_EASYTIER_IP` | `10.126.126.253` | EasyTier 对端/VPS 的隧道 IP；留空则关闭 EasyTier 健康检查 |
| `NETWATCH_NIGHTLY_START` / `NETWATCH_NIGHTLY_END` | `430` / `459` | 每日定时重启窗口（HHMM，去前导 0） |
| `NETWATCH_NIGHTLY_REBOOT` | `1` | 设为 `0` 关闭凌晨定时重启 |
| `NETWATCH_NIGHTLY_MIN_UPTIME` | `1800` | 定时重启要求的最小运行时间（秒） |
| `NETWATCH_REBOOT_LIMIT` | `2` | 故障重启每小时上限 |
| `NETWATCH_REBOOT_COOLDOWN` | `900` | 两次故障重启的最小间隔（秒） |
| `NETWATCH_DRYRUN` | `0` | 设为 `1` 只记录动作，不真正执行（便于验证） |
| `NETWATCH_LOG` / `NETWATCH_STATE` / `NETWATCH_PIDFILE` | `/root/...` | 自定义日志/状态/锁文件 |

## 三、自动处理规则（特殊情况清单）

| 情况 | 判定 | 自动动作 |
|---|---|---|
| WAN 物理链路断 / 网关不可达 | `carrier=0` 或网关 ping 不通，持续 90s | 复位 `eth0`（`ip link down/up` + `ifup wan`） |
| 同上，复位后仍不可达 | 持续 240s | `/etc/init.d/network restart` |
| 同上，仍不可达 | 持续 600s | **自动重启整机** |
| WAN 持续剧烈抖动 | 15 分钟内 `carrier_changes` 累计 ≥20 次 | **自动重启整机**（恢复 PHY 协商） |
| WAN 仅 100Mbps | 非 1000/2500M | 只告警，不自动复位；请查网线/上游口 |
| 仅外网不通、网关正常（ISP/上游） | 网关通但外网持续不通 | 5 分钟/15 分钟告警，**不重启**（避免无效重启风暴） |
| WiFi AP/网桥异常 | `hostapd`/`wpa_supplicant` 缺失、AP 接口缺失、未加入 LAN 网桥、LAN IP 丢失 | 45s 后 `wifi down/up`；180s 仍异常 → **自动重启整机** |
| WiFi 射频/信标卡死 | 两路 radio 的 `tx_stats` 发射计数在 60s 采样间隔内均不再增长 | 120s 仍停滞 → `wifi down/up`；复位后 240s 仍停滞 → **自动重启整机** |
| 关键服务缺失 | `hostapd`/`wpa_supplicant`/`dnsmasq`/`netifd`/`dropbear`/`easytier-core`/`ksmbd.mountd` 任一进程不存在 | 立即重启对应服务；持续 180s 仍缺失 → **自动重启整机** |
| EasyTier 组网隧道断（NAS/面板不可达） | WAN 正常但对端 EasyTier IP 不通 | 90s 后重启 EasyTier；300s 仍不通 → **自动重启整机** |
| 温度过高 | ≥72°C 持续 120s；或 ≥76°C 持续 30s | **自动重启整机**；≥68°C 记录告警 |
| 可用内存过低 | `MemAvailable` < 20MB 持续 90s | **自动重启整机** |
| 系统负载极端过高 | 1 分钟 load ≥80 持续 600s | **自动重启整机**（仅极端卡死）；load ≥20 记录告警 |
| 凌晨定时维护 | 每日 04:30–04:59；运行 ≥30 分钟；距上次重启 ≥30 分钟；当天未执行 | **强制自动重启整机** |
| 普通 WAN 抖动 | 未达到持续断网/剧烈抖动阈值 | 只记录日志；**不自动复位**（反复复位会把 PHY 推入协商死循环） |

### 防重启风暴

- 开机宽限 **180s**：避开启动期 PHY 重新协商，宽限内不动作。
- 故障重启：**每小时最多 2 次**，两次至少间隔 **15 分钟**；稳定在线 **30 分钟**后计数清零。
- 凌晨重启：每天只执行一次（`/root/.tr3000-nightly-reboot` 记录日期），不受故障重启次数限制。
- 单实例锁：`/var/run/tr3000-netwatch.pid`。
- 支持 `NETWATCH_DRYRUN=1` 做无副作用演练。

## 四、不自动重启的例外（保护数据/避免无效操作）

1. **USB/xhci、NTFS dirty、SMB 大文件写入**：只记录告警；写入期间的瞬时 USB 错误不会触发重启，避免把 NTFS 写坏。若同时出现关键服务缺失、EasyTier/网络持续不可用或极端高负载，才按上表处理。
2. **SMB 大文件写盘时 load 可能升到 30–50+**（CPU 仍大量 idle，主要为 I/O wait 与 D 状态进程）：仅在 load ≥80 持续 10 分钟才按“极端卡死”处理；普通高负载只告警，避免中断正常写入。
3. **仅 100Mbps 链路**：只告警；反复重启无法解决网线/水晶头/上游口问题。
4. **仅 ISP/上游断网**：不重启整机；保留现场等待上游恢复。
5. **整机彻底死机/断电**：脚本若无法运行，只能依靠 `mtk-wdt` 硬件看门狗或人工断电；建议配智能插座/检查电源。
6. **凌晨 04:30 重启会中断正在进行的 SMB 写入/下载**：请避免在该时段挂大文件拷贝；如不需要可设 `NETWATCH_NIGHTLY_REBOOT=0`。

## 五、验证与排障

```sh
# 健康状态
/usr/bin/tr3000-net-watchdog.sh --status
# 关注：wan carrier/speed、gateway/internet、wifi、services、easytier、temp、load1、reboot-state

# 查看日志
tail -50 /root/tr3000-netwatch.log
logread | grep tr3000-netwatch | tail -20

# 无副作用模拟：强制 WiFi 异常 / 温度过高 / 服务缺失 / EasyTier 断 / 夜间重启窗口
NETWATCH_DRYRUN=1 NETWATCH_BOOT_GRACE=0 NETWATCH_ONCE=1 \
  NETWATCH_FORCE_WIFI_BAD=1 /usr/bin/tr3000-net-watchdog.sh
NETWATCH_DRYRUN=1 NETWATCH_BOOT_GRACE=0 NETWATCH_ONCE=1 \
  NETWATCH_FAKE_HHMM=430 NETWATCH_FAKE_DATE=2026-12-19 \
  NETWATCH_NIGHTLY_MARKER=/tmp/nw-nightly-test \
  NETWATCH_NIGHTLY_MIN_UPTIME=0 /usr/bin/tr3000-net-watchdog.sh
```

- `WARN high load`：多为 SMB/USB/磁盘 I/O 阻塞，见 [`tr3000-stability-notes.md`](tr3000-stability-notes.md)。
- `WARN link speed=100M`：WAN 只协商到 100M，优先查网线/上游口/光猫。
- `WARN wifi abnormal` / `WiFi TX counters stagnant`：射频卡死；先 `wifi down/up`，仍不行看门狗会重启。
- `ACTION reboot`：确认日志中的原因与次数；若频繁触发，优先查硬件/线缆/电源，而不是简单关掉看门狗。

## 六、与硬件问题的边界

看门狗能自动恢复“软件状态卡死、射频卡死、服务退出、链路协商卡住”等可恢复故障；不能修复物理损坏。实测中反复触发重启通常对应以下硬件问题，建议同时处理：

- RTL8221B 2.5G WAN 口反复 Link Down/Up、只能 100M，或启动时 `rtl822xb_config_init failed` / `SerDes setup timed out` → 优先换 Cat6 网线、换上游千兆口；仍不稳定时升级 ImmortalWrt/内核或更换设备；
- WiFi 整体消失但 `hostapd` 还在 → 射频/固件卡死，重启可恢复；频繁发生需查供电/散热/硬件；
- USB/UAS + NTFS dirty + 高负载 → 先 `chkdsk`、检查 USB 线/硬盘柜供电，避免长期 `force` 挂载；
- 温度长期接近 70°C trip → 加强通风/散热，检查 5V/3A PD 电源。
