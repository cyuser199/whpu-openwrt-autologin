#!/usr/bin/lua
local json=require('luci.jsonc')
local fs=require('nixio.fs')
local base='/etc/portal-autologin/'
local function read(p) return fs.readfile(p) or '' end
local function run(c) local f=io.popen(c); local s=f:read('*a'); f:close(); return s end
local function reply(code,data)
 io.write('Status: '..code..'\r\nContent-Type: application/json; charset=utf-8\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n'..json.stringify(data)); os.exit(0)
end
local method=os.getenv('REQUEST_METHOD') or 'GET'
if method=='POST' then
 local host=os.getenv('HTTP_HOST') or ''
 local origin=os.getenv('HTTP_ORIGIN') or ''
 if host~='192.168.1.1:55554' or origin~='http://'..host then reply('403 Forbidden',{error='请求来源无效'}) end
 local size=tonumber(os.getenv('CONTENT_LENGTH')) or 0
 if size<1 or size>4096 then reply('400 Bad Request',{error='请求长度无效'}) end
 local data=json.parse(io.read(size))
 if type(data)~='table' or data.token~=read(base..'web-token') then reply('403 Forbidden',{error='请刷新页面后重试'}) end
 if data.action~='login' then reply('400 Bad Request',{error='未知操作'}) end
 local user=data.username
 local password=data.password
 if type(user)~='string' or #user<1 or #user>128 or user:find('[%c]') or type(password)~='string' or #password>256 or password:find('[%c]') then
  reply('400 Bad Request',{error='账号或密码格式无效'})
 end
 if password=='' and (user~=read(base..'username') or read(base..'password')=='') then reply('400 Bad Request',{error='更换账号时必须输入密码'}) end
 -- Stop the worker before changing the pair; manual operations are serialized by uhttpd -n 1.
 os.execute('/etc/init.d/portal-autologin stop >/dev/null 2>&1')
 local function save(name,value)
  local path=base..name..'.new'
  local f=io.open(path,'w'); if not f then return false end
  fs.chmod(path,'600')
  local ok=f:write(value); f:close()
  if not ok then fs.remove(path); return false end
  return fs.rename(path,base..name)
 end
 local oldUser=read(base..'username'); local oldPassword=read(base..'password')
 local called,ok=pcall(function()
  if password~='' and not save('password',password) then return false end
  return save('username',user)
 end)
 ok=called and ok
 if not ok then pcall(function() save('username',oldUser); save('password',oldPassword) end) end
 if not ok then
  os.execute('/etc/init.d/portal-autologin start >/dev/null 2>&1')
  reply('500 Internal Server Error',{error='保存配置失败'})
 end
 os.execute('sync')
 -- The fixed command never contains submitted credentials.
 local output=run('/usr/sbin/portal-autologin --once 2>&1; printf "\\nEXIT_CODE=%s" "$?"')
 local rc=tonumber(output:match('EXIT_CODE=(%d+)%s*$'))
 output=output:gsub('%s*EXIT_CODE=%d+%s*$','')
 if output=='' then output='认证未完成：请检查 WAN、Portal 响应或稍后重试。' end
 fs.writefile('/tmp/portal-web-last',output); fs.chmod('/tmp/portal-web-last','600')
 os.execute('/etc/init.d/portal-autologin start >/dev/null 2>&1')
 reply('200 OK',{ok=rc==0,message=output, saved=true})
elseif method~='GET' then reply('405 Method Not Allowed',{error='不支持的方法'}) end
local wan=json.parse(run('ubus call network.interface.wan status 2>/dev/null')) or {}
local device=wan.l3_device or ''
local code=''; local portal=false; local pageTitle=''; local captcha=false; local pageAvailable=false; local message='WAN 未就绪'
if wan.up and device:match('^[%w_.:%-]+$') then
 local f=run("mktemp /tmp/portal-web-probe.XXXXXX"):gsub('%s+$','')
 if f:match('^/tmp/portal%-web%-probe%.[%w]+$') then
  code=run("curl --noproxy '*' --interface '"..device.."' --connect-timeout 3 --max-time 8 -sS -o '"..f.."' -w '%{http_code}' http://connectivitycheck.gstatic.com/generate_204 2>/dev/null"):gsub('%s+$','')
  local html=read(f); fs.remove(f)
  portal=html:find('http://211.85.192.114:9090/zportal/login',1,true)~=nil
  pageTitle=html:match('<title[^>]*>(.-)</title>') or ''
  message=code=='204' and 'WAN 已联网' or (portal and '检测到校园网 Portal，等待认证' or '连通性未确认')
 end
end
if wan.up and device:match('^[%w_.:%-]+$') then
 local html=run("curl --noproxy '*' --interface '"..device.."' --connect-timeout 3 --max-time 8 -sS http://211.85.192.114:9090/zportal/loginForWeb 2>/dev/null")
 pageAvailable=html:find('id="login_form"',1,true)~=nil
 local title=html:match('<title[^>]*>(.-)</title>')
 if title then pageTitle=title:gsub('<[^>]+>',''):sub(1,256) end
 captcha=html:find("validCodeRequiredFlag = 'true' == 'true'",1,true)~=nil
end
local addr=wan['ipv4-address'] or {}
reply('200 OK',{
 username=read(base..'username'), password_saved=read(base..'password')~='', token=read(base..'web-token'),
 wan_up=wan.up==true, device=device, ip=addr[1] and addr[1].address or '', online=code=='204', http_code=code,
 portal_detected=portal, portal_page_available=pageAvailable, captcha_required=captcha, portal_url='http://211.85.192.114:9090/zportal/loginForWeb', portal_title=pageTitle,
 message=message, service=run('/etc/init.d/portal-autologin status 2>/dev/null'):gsub('%s+$',''),
 last_result=read('/tmp/portal-web-last'), last_event=read('/tmp/portal-auth-last')
})
