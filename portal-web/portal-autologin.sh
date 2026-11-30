#!/bin/sh
# Campus Portal authentication; credentials never enter command-line arguments.
umask 077
BASE='http://211.85.192.114:9090'
CONF=/etc/portal-autologin
PROBE='http://connectivitycheck.gstatic.com/generate_204'
log() { logger -t portal-autologin "$1"; printf '%s\n' "$1" > /tmp/portal-auth-last; printf '%s\n' "$1"; }
field() { sed -n "s/.*name=\"$1\"[^>]*value=\"\([^\"]*\)\".*/\1/p" "$2" | head -n 1; }
http() {
 printf '%s' "$stage" > "$tmp/stage"
 printf 'start_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$tmp/http-$stage.meta"
 curl --dump-header "$tmp/http-$stage.headers" --stderr "$tmp/http-$stage.error" --max-filesize 524288 --noproxy '*' --interface "$device" --connect-timeout 5 --max-time 20 -sS "$@"
 rc=$?
 printf 'curl_exit=%s\nend_utc=%s\n' "$rc" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$tmp/http-$stage.meta"
 return "$rc"
}
finish() {
 outcome=$1
 if [ -n "$tmp" ]; then
  printf '%s' "$stage" > "$tmp/stage"
  /usr/bin/lua /usr/sbin/portal-diagnostics "$tmp" "$outcome" || logger -t portal-autologin 'Diagnostic writer failed'
 fi
 [ -z "$tmp" ] || rm -rf "$tmp"
 rm -f /var/run/portal-autologin.lock/pid
 rmdir /var/run/portal-autologin.lock 2>/dev/null || true
}
once() (
 tmp=''
 lock=/var/run/portal-autologin.lock
 if ! mkdir "$lock" 2>/dev/null; then
  oldpid=$(cat "$lock/pid" 2>/dev/null)
  case "$oldpid" in ''|*[!0-9]*) return 1;; esac
  if kill -0 "$oldpid" 2>/dev/null; then return 1; fi
  rm -f "$lock/pid"
  rmdir "$lock" 2>/dev/null || return 1
  mkdir "$lock" || return 1
 fi
 echo "$$" > "$lock/pid"
 trap 'finish $?' EXIT
 trap 'exit 1' HUP INT TERM
 stage=wan
 tmp=$(mktemp -d /tmp/portal-autologin.XXXXXX) || return 1
 status=$(ubus call network.interface.wan status 2>/dev/null) || return 2
 printf '%s' "$status" > "$tmp/wan.json"
 up=$(printf '%s' "$status" | jsonfilter -e '@.up')
 [ "$up" = true ] || return 2
 device=$(printf '%s' "$status" | jsonfilter -e '@.l3_device')
 case "$device" in ''|*[!a-zA-Z0-9_.:-]*) return 1;; esac
 stage=probe
 code=$(http -o "$tmp/probe" -w '%{http_code}' "$PROBE" 2>/dev/null) || return 3
 if [ "$code" = 204 ]; then echo 'ONLINE: HTTP 204'; return 0; fi
 printf 'non-204 probe\n' > "$tmp/network-anomaly"
 # Do not submit credentials to any unexpected captive portal.
 grep -q 'name="CMCCWLANFORM"' "$tmp/probe" || return 1
 grep -Fq "action=\"$BASE/zportal/login\"" "$tmp/probe" || return 1
 for k in yxuserip nasip mac; do
  value=$(field "$k" "$tmp/probe")
  case "$value" in ''|*[!0-9a-fA-F.:]*) log 'Unexpected portal network parameters; skipped.'; return 1;; esac
  printf '%s' "$value" > "$tmp/$k"
 done
 wlanacname=$(field wlanacname "$tmp/probe")
 stage=login-page
 http -G -c "$tmp/cookies" -b "$tmp/cookies" -o "$tmp/login.html" \
  --data-urlencode "yxuserip@$tmp/yxuserip" --data-urlencode "nasip@$tmp/nasip" \
  --data-urlencode "mac@$tmp/mac" --data-urlencode "wlanacname=$wlanacname" \
  "$BASE/zportal/loginForWeb" 2>/dev/null || return 3
 grep -q 'id="login_form"' "$tmp/login.html" || return 1
 if grep -q "validCodeRequiredFlag = 'true' == 'true'" "$tmp/login.html"; then
  log 'Portal requires CAPTCHA; manual authentication needed.'; return 1
 fi
 for k in ssid mac t wlanacname url nasip wlanuserip; do
  value=$(field "$k" "$tmp/login.html")
  case "$k" in mac|t|url|nasip|wlanuserip) [ -n "$value" ] || return 1;; esac
  printf '%s' "$value" > "$tmp/form-$k"
 done
 [ -s "$CONF/username" ] && [ -s "$CONF/password" ] || return 1
 stage=login-submit
 printf '%s\n' 'POST /zportal/login/do; fields=username,pwd,validCodeFlag,validCode,qrCodeId,ssid,mac,t,wlanacname,url,nasip,wlanuserip; credentials and dynamic values omitted' > "$tmp/request-summary"
 http -b "$tmp/cookies" -c "$tmp/cookies" -o "$tmp/result.json" \
  -H 'X-Requested-With: XMLHttpRequest' -H "Origin: $BASE" -e "$BASE/zportal/loginForWeb" \
  --data-urlencode "username@$CONF/username" --data-urlencode "pwd@$CONF/password" \
  --data-urlencode 'validCodeFlag=false' --data-urlencode 'validCode=' --data-urlencode 'qrCodeId=' \
  --data-urlencode "ssid@$tmp/form-ssid" --data-urlencode "mac@$tmp/form-mac" \
  --data-urlencode "t@$tmp/form-t" --data-urlencode "wlanacname@$tmp/form-wlanacname" \
  --data-urlencode "url@$tmp/form-url" --data-urlencode "nasip@$tmp/form-nasip" \
  --data-urlencode "wlanuserip@$tmp/form-wlanuserip" "$BASE/zportal/login/do" 2>/dev/null || return 3
 result=$(jsonfilter -i "$tmp/result.json" -e '@.result' 2>/dev/null)
 case "$result" in success|online) ;; '') log 'Missing or invalid authentication result; retry in 60 seconds.'; return 3;; *) log 'Authentication not confirmed; diagnostic details saved; retry in 15 minutes.'; return 1;; esac
 for attempt in 1 2 3; do
  stage=verify-$attempt
  code=$(http -o "$tmp/verify" -w '%{http_code}' "$PROBE" 2>/dev/null)
  if [ "$code" = 204 ]; then log 'Authentication succeeded; WAN verified HTTP 204.'; return 0; fi
  sleep 2
 done
 log 'Portal accepted request but connectivity not verified; backing off.'
 return 1
)
case "${1:---once}" in
 --once) once; exit $?;;
 --daemon)
  trap 'exit 0' TERM INT
  while :; do
   once >/dev/null
   rc=$?
   case "$rc" in 0) delay=120;; 2) delay=30;; 3) delay=60;; *) delay=900;; esac
   sleep "$delay" &
   wait "$!"
  done;;
 *) echo 'Usage: portal-autologin [--once|--daemon]' >&2; exit 2;;
esac
