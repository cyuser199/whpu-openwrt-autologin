# 武汉轻工大学 OpenWrt 自动登录插件

面向武汉轻工大学校园网的 OpenWrt Portal 自动认证插件。路由器通过 WAN 检测联网状态，识别武汉轻工大学校园网认证入口后，使用你在管理页保存的校园网账号完成登录。

## 功能

- 开机启动认证和管理服务。联网后定期检查，掉线后按不同失败类型退避重试。
- 在局域网打开管理页，查看 WAN、Portal 检测和最近一次认证结果。
- 支持从网页保存账号并触发认证。已经联网时保留当前会话。
- 遇到验证码时提示手动认证。
- 可选故障诊断和脱敏页面快照，默认关闭。

## 安装

公开发行包使用 IPK，适用于装有 opkg 的 OpenWrt 23.05 和 24.10。IPK 标记为 all，脚本和网页与 CPU 架构无关，运行依赖由目标设备的软件源提供。OpenWrt 25.12 使用 apk，需要不同格式的安装包。

从 [Release](https://github.com/cyuser199/whpu-openwrt-autologin/releases) 下载 whpu-portal_1.0.0-1_all.ipk 并上传至路由器的 /tmp 目录，再运行：

~~~sh
opkg update
opkg install /tmp/whpu-portal_1.0.0-1_all.ipk
~~~

接入路由器 LAN 或 Wi-Fi，在浏览器打开路由器的 LAN 地址并加上 55554 端口。例如路由器地址为 192.168.1.1 时，打开 http://192.168.1.1:55554/，填写自己的校园网账号和密码，选择「保存并认证」。

管理页使用 HTTP，沿用原工程的局域网访问方式。请在可信局域网使用，并让路由器的 WAN 防火墙阻止外部访问管理端口。安装包不包含账号、密码、令牌或诊断记录。

## 查看状态

~~~sh
/etc/init.d/whpu-portal-login status
/etc/init.d/whpu-portal-web status
logread -e whpu-portal
~~~

诊断默认关闭。闪存有足够空间时，可在路由器上创建空文件 /etc/whpu-portal/diagnostics.enabled，启用后诊断记录写到 /root/whpu-portal-logs。

## 从源码打包

在仓库根目录运行：

~~~sh
python3 portal-web/build-ipk.py
~~~

生成文件位于 portal-web 目录，构建只需要 Python 标准库。公开版打包前已检查包结构、Shell 脚本和页面 JavaScript，并核对 OpenWrt 23.05.5、24.10.4 的 mipsel_24kc 软件源依赖。

本项目由个人维护，与武汉轻工大学官方无关联。
