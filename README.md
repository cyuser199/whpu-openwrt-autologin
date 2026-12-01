# 武汉轻工大学 OpenWrt 自动登录插件

面向武汉轻工大学校园网的 OpenWrt Portal 自动认证插件。路由器通过 WAN 检测联网状态，识别武汉轻工大学校园网认证入口后，使用你在管理页保存的校园网账号完成登录。

## 功能

- 开机启动认证和管理服务。联网后定期检查，掉线后按不同失败类型退避重试。
- 在局域网打开管理页，查看 WAN、Portal 检测和最近一次认证结果。
- 支持从网页保存账号并触发认证。已经联网时保留当前会话。
- 遇到验证码时提示手动认证。
- 可选故障诊断和脱敏页面快照，默认关闭。

## 安装

| OpenWrt 版本 | 软件包 |
| --- | --- |
| 25.12（`apk`） | [APK 发行版与签名文件](https://github.com/cyuser199/whpu-openwrt-autologin/releases/tag/v1.0.0-apk.1) |
| 23.05 / 24.10（`opkg`） | [IPK 发行版](https://github.com/cyuser199/whpu-openwrt-autologin/releases/tag/v1.0.0) |

APK 标记为 `noarch`，IPK 标记为 `all`。脚本和网页与 CPU 架构无关，运行依赖由目标设备的软件源提供。

### OpenWrt 25.12 通过 LuCI 安装签名版 APK

1. 下载 `whpu-portal-1.0.0-r1-signed.apk`、`whpu-portal-local.pem` 和 `SHA256SUMS`，核对 APK 和公钥的 SHA-256。Linux 上可在下载目录运行 `sha256sum -c --ignore-missing SHA256SUMS`，Windows PowerShell 可用 `Get-FileHash` 并和清单逐项比较。
2. 将公钥上传至路由器的 `/tmp/whpu-portal-local.pem`，登录路由器 SSH 后临时导入。若同名文件已存在，先核对其指纹。

   ~~~sh
   (set -C; umask 022; cat /tmp/whpu-portal-local.pem > /etc/apk/keys/whpu-portal-local.pem)
   ~~~

3. 打开 LuCI 的「系统 → 软件包 → 上传软件包」，选择签名版 APK。核对确认框里的 SHA-256，然后点「安装」。
4. 通过 SSH 运行 `apk info -e whpu-portal`，并按下方「查看状态」检查两个服务。若看到 `Unexpected end of JSON input`，先用这些命令确认结果。小米 4A 百兆版（OpenWrt 25.12.5、ramips/mt76x8、mipsel_24kc）实测遇到该提示后，软件包仍已成功安装，认证页面可以打开。本 APK 的校园网实际认证尚未实测。
5. 确认安装后，可删除本次新增的公钥和上传副本。后续重装同一签名版时可重新导入公钥。

   ~~~sh
   rm /etc/apk/keys/whpu-portal-local.pem /tmp/whpu-portal-local.pem
   ~~~

发行版附的是项目发布公钥。单独上传未签名 APK 时，OpenWrt 25.12 的部分 LuCI 版本会报 `UNTRUSTED signature`。 [LuCI 问题记录](https://github.com/openwrt/luci/issues/8482)

### OpenWrt 23.05 / 24.10 安装 IPK

下载 `whpu-portal_1.0.0-1_all.ipk` 并上传至路由器的 `/tmp` 目录，再运行以下命令。

~~~sh
opkg update
opkg install /tmp/whpu-portal_1.0.0-1_all.ipk
~~~

### 打开校园网认证页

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

### APK 构建版本与签名

发行版包含两个 OpenWrt APK。它们都安装为 `whpu-portal 1.0.0-r1`。

- `whpu-portal-1.0.0-r1.apk` 是未签名构建产物。
- `whpu-portal-1.0.0-r1-signed.apk` 是供 LuCI 上传安装的签名版。
- `whpu-portal-local.pem` 是验证本次签名的 ECDSA P-256 公钥。`SHA256SUMS` 包含以上三个文件的 SHA-256。

本次使用 Alpine `apk-tools 3.0.9` 的 `mkpkg` 构建 APK v3，设置 `noarch`、deflate 压缩和 `--compat 3.0.5`。APK 与 IPK 使用同一套插件源文件和服务脚本，APK 使用 OpenWrt 的 APK 安装与卸载钩子。

可在带有 apk-tools 3.x 的 Linux 环境中校验发布包签名。下载已签名 APK 和公钥后，运行以下命令。

~~~sh
mkdir -p whpu-keys
cp whpu-portal-local.pem whpu-keys/
apk verify --keys-dir "$PWD/whpu-keys" whpu-portal-1.0.0-r1-signed.apk
~~~

本次签名使用独立生成的密钥。需要给自用构建签名时，可单独生成自己的密钥并签署 APK 副本。

~~~sh
umask 077
openssl ecparam -name prime256v1 -genkey -noout -out whpu-private.pem
openssl pkey -in whpu-private.pem -pubout -out whpu-public.pem
cp whpu-portal-1.0.0-r1.apk whpu-custom-signed.apk
apk adbsign --allow-untrusted --sign-key whpu-private.pem whpu-custom-signed.apk
~~~

本项目由个人维护，与武汉轻工大学官方无关联。
