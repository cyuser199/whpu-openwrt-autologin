from __future__ import annotations

import argparse
import gzip
import io
from pathlib import Path
import tarfile


PACKAGE = "whpu-portal"
VERSION = "1.0.0-1"
SOURCE = Path(__file__).resolve().parent
STATE = "/tmp/whpu-portal"
CONFIG = "/etc/whpu-portal"
APP = "/usr/lib/whpu-portal"


def source(name: str) -> str:
    return (SOURCE / name).read_text(encoding="utf-8")


def replace(text: str, old: str, new: str) -> str:
    if old not in text:
        raise ValueError(f"Source layout changed: {old!r}")
    return text.replace(old, new)


def common_paths(text: str) -> str:
    for old, new in {
        "/etc/init.d/portal-autologin": "/etc/init.d/whpu-portal-login",
        "/usr/sbin/portal-autologin": f"{APP}/login.sh",
        "/usr/sbin/portal-diagnostics": f"{APP}/diagnostics.lua",
        "/usr/sbin/portal-page-capture": f"{APP}/page-capture.lua",
        "/etc/portal-autologin": CONFIG,
        "/var/run/portal-autologin.lock": f"{STATE}/attempt.lock",
        "/tmp/portal-auth-last": f"{STATE}/auth-last",
        "/tmp/portal-web-last": f"{STATE}/web-last",
        "/tmp/portal-diag-state.json": f"{STATE}/diag-state.json",
        "/tmp/portal-autologin.": f"{STATE}/attempt.",
        "/tmp/portal%-autologin%.": "/tmp/whpu%-portal/attempt%.",
        "/tmp/portal-web-probe.": f"{STATE}/web-probe.",
        "/tmp/portal%-web%-probe%.": "/tmp/whpu%-portal/web%-probe%.",
        "/root/portal-logs": "/root/whpu-portal-logs",
    }.items():
        text = text.replace(old, new)
    return text


def build_files() -> dict[str, tuple[str, int]]:
    login = common_paths(source("portal-autologin.sh"))
    login = replace(login, "once() (\n", f'''once() (
 if [ ! -s "$CONF/username" ] || [ ! -s "$CONF/password" ]; then
  echo 'Campus credentials not configured.'
  return 2
 fi
''')
    login = replace(login, 'if [ -n "$tmp" ]; then',
                    'if [ -n "$tmp" ] && [ -f "$CONF/diagnostics.enabled" ]; then')
    login = replace(login, "Authentication not confirmed; diagnostic details saved;",
                    "Authentication not confirmed;")
    login = replace(login, "logger -t portal-autologin", "logger -t whpu-portal")

    api = common_paths(source("api.lua"))
    api = replace(api, "local method=os.getenv", '''local bind=os.getenv('SERVER_ADDR') or ''
local port=os.getenv('SERVER_PORT') or ''
local expected=bind..':'..port
if not bind:match('^%d+%.%d+%.%d+%.%d+$') or port~='55554' or os.getenv('HTTP_HOST')~=expected then
 reply('403 Forbidden',{error='请求地址无效'})
end
local method=os.getenv''')
    api = replace(api, "host~='192.168.1.1:55554'", "host~=expected")
    api = replace(api, "read(base..'web-token')", f"read('{STATE}/web-token')")
    api = replace(api, " os.execute('sync')\n", "")
    api = replace(api, " os.execute('/etc/init.d/whpu-portal-login stop >/dev/null 2>&1')",
                  """ local stop_rc=os.execute('/etc/init.d/whpu-portal-login stop >/dev/null 2>&1')
 if stop_rc~=0 then reply('503 Service Unavailable',{error='认证服务暂时无法停止，请稍后重试'}) end""")

    prepare = r"""#!/bin/sh
set -eu
umask 077
mkdir -p /etc/whpu-portal /tmp/whpu-portal
chmod 700 /etc/whpu-portal /tmp/whpu-portal
for name in username password; do
    path="/etc/whpu-portal/$name"
    [ ! -e "$path" ] || chmod 600 "$path"
done
token=/tmp/whpu-portal/web-token
if [ ! -s "$token" ]; then
    tmp=$(mktemp /tmp/whpu-portal/token.XXXXXX)
    trap 'rm -f "$tmp"' EXIT
    dd if=/dev/urandom bs=32 count=1 2>/dev/null | sha256sum | cut -d' ' -f1 | tr -d '\n' > "$tmp"
    [ "$(wc -c < "$tmp")" -eq 64 ]
    mv "$tmp" "$token"
fi
"""
    login_service = common_paths((SOURCE.parent / "portal-autologin.init").read_text(encoding="utf-8"))
    login_service = replace(login_service, "start_service() {\n",
                            f"start_service() {{\n {APP}/prepare || return 1\n")
    web_service = """#!/bin/sh /etc/rc.common
START=96
STOP=09
USE_PROCD=1
start_service() {
 /usr/lib/whpu-portal/prepare || return 1
 local addr
 addr=$(ubus -t 5 call network.interface.lan status 2>/dev/null | jsonfilter -e '@["ipv4-address"][0].address' 2>/dev/null)
 if [ -z "$addr" ]; then
  addr=$(uci -q get network.lan.ipaddr | awk 'NR==1 { print $1 }' | cut -d/ -f1)
 fi
 case "$addr" in ''|*[!0-9.]*) return 1;; esac
 procd_open_instance
 procd_set_param command /usr/sbin/uhttpd -f -p "$addr:55554" -h /www/whpu-portal -r WHPU-Portal -x /cgi-bin -I index.html -D -S -n 1 -N 8 -t 180 -T 190
 procd_set_param respawn 3600 5 5
 procd_close_instance
}
"""
    docs = """# 武汉轻工大学校园网认证

本包针对使用 opkg 的 OpenWrt 23.05／24.10。安装成功后，接入路由器 LAN 或 Wi-Fi，在浏览器打开 http://<路由器的 LAN IPv4>:55554/。页面沿用原工程的 LAN 访问方式，适用于可信 LAN。若管理地址改变，重启认证网页服务使它重新绑定新地址。

登录和网页服务默认开机启动。包中没有账号、密码或令牌。首次在网页填写账号后，信息以仅 root 可读的权限保存在 /etc/whpu-portal。自动提交只针对工程识别的校园网认证入口，遇到验证码时需要手动认证。

故障快照和页面抓取保留在包内，默认关闭。如设备有足够闪存，创建空文件 /etc/whpu-portal/diagnostics.enabled 即可启用，记录存放在 /root/whpu-portal-logs。卸载时不会删除运行时生成的账号文件和诊断记录。

服务状态可用 /etc/init.d/whpu-portal-login status 和 /etc/init.d/whpu-portal-web status 查看。
"""
    return {
        f"{APP}/prepare": (prepare, 0o700),
        f"{APP}/login.sh": (login, 0o700),
        f"{APP}/diagnostics.lua": (common_paths(source("portal-diagnostics.lua")), 0o600),
        f"{APP}/page-capture.lua": (common_paths(source("portal-page-capture.lua")), 0o600),
        "/etc/init.d/whpu-portal-login": (login_service, 0o755),
        "/etc/init.d/whpu-portal-web": (web_service, 0o755),
        "/www/whpu-portal/cgi-bin/api": (api, 0o755),
        "/www/whpu-portal/index.html": (source("index.html"), 0o644),
        "/usr/share/doc/whpu-portal/README.md": (docs, 0o644),
    }


def archive(files: dict[str, tuple[bytes, int]]) -> bytes:
    stream = io.BytesIO()
    with tarfile.open(fileobj=stream, mode="w", format=tarfile.GNU_FORMAT) as tar:
        for name, (payload, mode) in files.items():
            entry = tarfile.TarInfo("./" + name.lstrip("/"))
            entry.size = len(payload)
            entry.mode = mode
            tar.addfile(entry, io.BytesIO(payload))
    return gzip.compress(stream.getvalue(), mtime=0)


def build() -> bytes:
    payload = {name: (txt.encode("utf-8"), mode) for name, (txt, mode) in build_files().items()}
    data = archive(payload)
    control = f"""Package: {PACKAGE}
Version: {VERSION}
Architecture: all
Depends: curl, lua, luci-lib-jsonc, luci-lib-nixio, ubus, uci, jsonfilter, uhttpd
Section: net
Priority: optional
Maintainer: Local package
Installed-Size: {len(gzip.decompress(data))}
Description: Wuhan Polytechnic University campus portal login and LAN management
"""
    preinst = """#!/bin/sh
if [ -z "$IPKG_INSTROOT" ] && [ ! -x /etc/init.d/whpu-portal-web ] && netstat -ltn 2>/dev/null | grep -q ':55554[[:space:]]'; then
    echo 'WHPU Portal: TCP port 55554 is already in use.' >&2
    exit 1
fi
exit 0
"""
    meta = {
        "control": (control, 0o644),
        "preinst": (preinst, 0o755),
        "postinst": ('#!/bin/sh\n. "$IPKG_INSTROOT/lib/functions.sh"\ndefault_postinst "$0" "$@"\n', 0o755),
        "prerm": ('#!/bin/sh\n. "$IPKG_INSTROOT/lib/functions.sh"\ndefault_prerm "$0" "$@"\n', 0o755),
    }
    return archive({
        "debian-binary": (b"2.0\n", 0o644),
        "data.tar.gz": (data, 0o644),
        "control.tar.gz": (archive({n: (s.encode(), m) for n, (s, m) in meta.items()}), 0o644),
    })


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Build the OpenWrt opkg package.")
    parser.add_argument("--output", type=Path, default=SOURCE / f"{PACKAGE}_{VERSION}_all.ipk")
    args = parser.parse_args()
    with args.output.open("xb") as target:
        target.write(build())
    print(args.output)
