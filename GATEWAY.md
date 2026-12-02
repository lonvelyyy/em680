# EM680 多网关配置

应用 `.#em680` 后，原生 Tailscale 会通告 EM680 为出口节点并接收 Tailnet 子网路由。首次发布出口时，在 Tailscale 管理台确认出口已获批。后台 Mihomo 按系统 IPv4 默认路由选择实体网卡。网卡变化时会重新启动对应出站并沿用原来的 Tailscale 登录状态。热点子网留待网段确定后配置。

Clash Verge 的桌面自启已关闭，使用时手动打开。分别导入 `/etc/dual-gateway/` 下的 `Tailscale-k80pro.yaml`、`Tailscale-um750l.yaml` 和 `Tailscale-em680.yaml`，在「配置」页切换。原有 `VPS-Ordinary` 继续作为单独的订阅使用。三份 Tailscale 配置均排除从 `tailscale0` 进入的流量，避免收到的出口流量再次被本机 Clash TUN 接管。

在 EM680 本机创建权限为 `0600` 的 `/var/lib/dual-gateway/exits.json`，填写要使用的网关。下面是占位地址。

```json
{
  "k80pro": "100.64.0.10",
  "um750l": "100.64.0.11",
  "em680": "100.64.0.12"
}
```

每个网关对应一个后台服务。首次配置地址后，用 `sudo systemctl restart dual-gateway-exit-k80pro.service` 一类的命令启动相应服务，首次使用时按服务日志里的提示加入 Tailnet。授权与登录状态保存在本机。
