# TR3000 长期运行稳定性排查笔记

> 记录 TR3000（ImmortalWrt 24.10.7 / MT7981B / RTL8221B 2.5G PHY / ksmbd / EasyTier）在 7×24 运行、长时间写入 NAS 场景下的常见异常、定位命令与处理建议。配套自动恢复脚本见 [`tr3000-net-watchdog.md`](tr3000-net-watchdog.md)。

## 一、常见故障模式与判断

### 1. WAN 反复掉线 / 只能 100Mbps（RTL8221B / 网线 / 上游口）

**现象**
- 上网周期性中断、EasyTier 掉线、无法远端访问；
- `eth0` 反复 Link Down/Up，`carrier_changes` 持续增长；
- 最终稳定在 100Mbps，或重启后 `eth0` 一直 DOWN。

**检查**
```sh
dmesg | grep -E 'eth0|RTL8221|SerDes|Link is'
for f in carrier speed carrier_changes; do echo -n "$f="; cat /sys/class/net/eth0/$f; echo; done
ip route; ip addr show eth0
```

**常见输出**
```text
RTL8221B-VB-CG 2.5Gbps PHY (C45) mdio-bus:01: rtl822xb_config_init failed: -110
RTL8221B-VB-CG 2.5Gbps PHY (C45) mdio-bus:01: SerDes setup timed out, retrying
eth0: Link is Up - 1Gbps/Full ... / Link is Down ... / Link is Up - 100Mbps/Full
```

**处理**
1. 换一根完好的 Cat5e/Cat6 网线，换上游光猫/主路由的另一个千兆口；
2. 确认上游口本身是 1G/2.5G，并查看光猫侧是否有端口掉线日志；
3. 重启后若 `eth0` 仍 DOWN，先尝试 `ip link set eth0 down; sleep 3; ip link set eth0 up; ifup wan`；仍不行再冷启动（拔电 30 秒）；
4. 这是 Cudy TR3000 + RTL8221B 的已知问题（见 [OpenWrt #17232](https://github.com/openwrt/openwrt/issues/17232)、[PR #17701](https://github.com/openwrt/openwrt/pull/17701)）；线缆/口都排除后，再考虑升级固件/内核或更换设备；
5. 不要用“检测抖动就反复 `eth0` down/up”的脚本：反复复位会把 PHY 推进协商死循环，让 100M 稳定链路变成持续掉线。看门狗只在 **WAN 持续 down ≥90s** 时才复位。

### 2. WiFi 全部消失，但 hostapd 还显示 AP-ENABLED

**现象**
- 手机/电脑完整扫描找不到 `TR3000-5G` / `TR3000-2.4G`；已有客户端断连；
- 路由器内 `wifi status`、`iw dev`、`hostapd` 进程均正常，`get_status` 返回 `ENABLED`；
- `wifi reload`、`wifi down/up` 均不能恢复，**重启后才恢复**。

**检查**
```sh
iw dev | grep -E 'Interface|ssid|channel'
ubus call hostapd.phy1-ap0 get_status | head -20
ps | grep -E 'hostapd|wpa_supplicant' | grep -v grep
dmesg | grep -iE 'mt76|wmac|phy0|phy1' | tail -30
# 健康时两路 radio 的 TX 计数应持续增长（beacon ~10/s）
grep -E 'Tx single-user successful MPDU counts' \
  /sys/kernel/debug/ieee80211/phy0/mt76/tx_stats \
  /sys/kernel/debug/ieee80211/phy1/mt76/tx_stats
```

**处理**
- 看门狗通过“两路 radio TX 计数均停滞”检测这类卡死：先 `wifi down/up`，仍停滞则自动重启；
- 若 SSID 恢复后仍无法关联，先排查客户端/信道（换 2.4G/5G 或改信道）；仍不行再重启；
- 频繁发生优先查供电/散热/USB 负载，必要时换机；每天 04:30 定时重启可降低夜间长期运行后的卡死概率。

### 3. 长时间 SMB 写入后变慢/断网：USB/UAS、NTFS dirty、高负载

**现象**
- 大文件拷贝/备份时路由器 SSH 卡顿、Web 面板打不开、WiFi/上网短暂中断；
- `load average` 很高，但 CPU 大量 idle，D 状态进程多（ksmbd/kworker）；
- 日志出现 USB/xhci、NTFS、ksmbd 报错。

**检查**
```sh
uptime; cat /proc/loadavg; top -b -n 1 | head -20
dmesg | grep -iE 'xhci|usb|uas|ntfs|i/o error|reset' | tail -40
dmesg | grep -c 'xhci-mtk'
ps | grep -E 'ksmbd|kworker' | grep -v grep
df -h /mnt/* 2>/dev/null
```

**典型报错**
```text
xhci-mtk 11200000.usb: ERROR Transfer event for unknown stream ring slot 1 ep 6
ntfs3: sdb2: MFT: r=..., expect seq=1 instead of 0!
ntfs3: sdb2: volume is dirty and "force" flag is not set!
ksmbd: Unimplemented Fileinfoclass :39
```

**处理**
1. 先停止 NAS 写入；在 Windows 上对相关 NTFS 分区运行 `chkdsk X: /f`（务必先备份）；
2. 检查 USB 线、硬盘盒供电与接口；本仓库的 `tr3000-mount.sh` 使用 `force` 仅用于临时救急，不要长期依赖；
3. SMB 大文件写入尽量走 `eth1` 有线（`eth1` 当前 down 时全部流量走 WiFi，CPU/射频压力更大）；
4. 可评估关闭 UAS（`usb-storage.quirks=<VID:PID>:u`）或改用 ext4/专用 NAS；
5. 看门狗对 USB/xhci/NTFS 瞬时错误**只告警不重启**，避免中断写入把 NTFS 写坏；仅 load ≥80 持续 10 分钟或关键服务持续缺失才重启。

### 4. 温度接近 70°C trip / 供电不稳

**现象**
- CPU 温度长时间 70°C 左右（thermal trip 70°C），WiFi/PHY 也偏高；
- 写入时温度上升，伴随重启、WiFi 卡死、PHY 掉线。

**检查**
```sh
for f in /sys/class/thermal/thermal_zone*/temp; do echo -n "$f="; cat $f; echo; done
for f in /sys/class/hwmon/hwmon*/temp*_input; do echo -n "$f="; cat $f; echo; done
cat /proc/loadavg
```

**处理**：移出封闭弱电箱、加散热片/小风扇；使用 5V/3A PD 适配器和质量好的 USB-C 线；必要时拔电 30 秒冷启动。看门狗在 ≥72°C 持续 120s 或 ≥76°C 持续 30s 时自动重启，并记录 ≥68°C 告警。

### 5. EasyTier 隧道断 / NAS 面板不可达

**现象**：LAN 正常、WAN 正常，但 VPS 无法访问 `10.126.126.1`，sshfs/NAS 页面挂起。

**检查**
```sh
ps | grep easytier | grep -v grep
ping -c 2 <VPS_EASYTIER_IP>     # 例如 10.126.126.253
ip route
```

**处理**：看门狗 90s 后重启 EasyTier，300s 仍不通则重启整机；VPS 侧也需检查 `easytier-core`、公网端口 11010 与防火墙。

## 二、现场排查顺序建议

1. **先看链路**：`eth0 carrier/speed/carrier_changes`、`dmesg` 的 RTL8221B/SerDes/Link；
2. **再看 WiFi**：SSID 是否存在、`hostapd` 状态、TX 计数是否增长；
3. **再看服务**：`hostapd/wpa_supplicant/dnsmasq/netifd/dropbear/easytier/ksmbd`；
4. **最后看负载/存储**：load、D 状态进程、xhci/NTFS/ksmbd 报错、温度；
5. **保留证据**：`/root/tr3000-netwatch.log`、`/root/tr3000-boot-*.log`（重启前内核/系统日志快照）；建议再外发一份到 VPS 或串口，便于追溯整机重启原因。

## 三、不要做的事

- 不要用“Link 抖动就自动复位 `eth0`”的策略（会把 PHY 推入协商循环）；
- 不要在 SMB 大文件写入中自动重启；夜间 04:30 定时重启也要避开大文件拷贝；
- 不要长期 `force` 挂载 dirty 的 NTFS，或反复直接断电；
- 不要把 445 暴露到公网；外网 SMB 走 EasyTier 隧道。
