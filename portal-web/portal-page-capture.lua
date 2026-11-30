#!/usr/bin/lua
local fs=require('nixio.fs');local json=require('luci.jsonc')
local function escape(s)
 return tostring(s or ''):gsub('&','&amp;'):gsub('<','&lt;'):gsub('>','&gt;'):gsub('"','&quot;'):gsub("'",'&#39;')
end
local function renderRecord(page,raw,stamp,http)
 local response=json.parse(raw or '');if type(response)~='table' then response={} end
 local result=type(response.result)=='string' and response.result or '未记录'
 local message=type(response.message)=='string' and response.message or ''
 if message=='' then message=(result=='success' or result=='online') and '服务器返回认证成功。' or '未记录具体原因，请查看同目录诊断文件。' end
 local panel='<aside id="capture-auth-result" style="box-sizing:border-box;position:relative;z-index:999999;margin:16px auto;padding:20px 24px;width:calc(100% - 32px);max-width:1180px;border:2px solid #b42318;border-radius:12px;background:#fff1f0;color:#631414;font:15px/1.65 system-ui,Microsoft YaHei,sans-serif;text-align:left">'
 panel=panel..'<div style="font-size:12px;font-weight:600;color:#9c362c">故障快照 · 当次认证响应</div><h2 style="margin:6px 0 10px;font-size:24px;color:#9b1c13">'..escape(message)..'</h2>'
 panel=panel..'<div>认证结果：<strong>'..escape(result)..'</strong>　HTTP 状态：'..escape(http or '未记录')..'</div><div>记录时间：'..escape(stamp or '未记录')..'</div>'
 panel=panel..'<p style="font-size:12px;margin:12px 0 0;color:#765252">此区域由记录工具根据当次保存的服务器响应补充，用于还原诊断上下文；并非原网页弹窗或原始屏幕截图。下方保留当次登录界面。</p></aside>'
 local count;page,count=page:gsub('(<[Bb][Oo][Dd][Yy][^>]*>)',function(tag)return tag..panel end,1)
 if count==0 then page=panel..page end
 return page
end
if arg[1]=='--render' then
 local function readfile(path)return fs.readfile(path) or '' end
 local http=readfile(arg[6] or ''):match('HTTP/%S+%s+(%d+)')
 local page=renderRecord(readfile(arg[2]),readfile(arg[3]),arg[5],http)
 assert(fs.writefile(arg[4],page));fs.chmod(arg[4],'600');os.exit(0)
end
local src,dest=arg[1],arg[2]
assert(src and src:match('^/tmp/portal%-autologin%.[%w]+$'))
assert(dest and (dest:match('^/root/portal%-logs/[%w%-]+/page$') or dest:match('^/tmp/portal%-page%-test[%w%-]*/page$')))
local function read(p) return fs.readfile(p) or '' end
local function write(p,s) assert(fs.writefile(p,s));fs.chmod(p,'600') end
local function quote(s) return "'"..s:gsub("'","'\\''").."'" end
local function run(s) local f=io.popen(s);local b=f:read('*a');f:close();return b end
fs.mkdir(dest);fs.chmod(dest,'700');fs.mkdir(dest..'/assets');fs.chmod(dest..'/assets','700')
local base='http://211.85.192.114:9090'
local wan=json.parse(read(src..'/wan.json')) or json.parse(run('ubus call network.interface.wan status')) or {}
local device=wan.l3_device or '';assert(device:match('^[%w_.:%-]+$'),'WAN device unavailable')
local deadline=os.time()+45;local total=0;local report={};local cache={};local seq=0
local function fetch(url,path,args)
 if os.time()>=deadline or total>=8388608 then return false,'capture budget exceeded' end
 local timeout=math.max(1,math.min(6,deadline-os.time()))
 local cmd="curl --noproxy '*' --proto '=http' --interface "..quote(device)..' --connect-timeout 2 --max-time '..timeout..' --max-filesize 2097152 -fsS -o '..quote(path)..' '..(args or '')..' '..quote(url)..' 2>/dev/null; printf "%s" "$?"'
 local rc=run(cmd);local size=(fs.stat(path) or {}).size or 0;total=total+size
 return rc=='0',rc
end
local page=read(src..'/login.html');local source='original authentication page'
if page=='' and read(src..'/nasip')~='' then
 local ip=read(src..'/yxuserip');if ip=='' then local a=wan['ipv4-address'] or {};ip=a[1] and a[1].address or '' end
 local nas=read(src..'/nasip')
 local mac=read(src..'/mac');if mac=='' then mac=read('/sys/class/net/'..device..'/address'):gsub('%s+$','') end
 local args='-G --data-urlencode '..quote('yxuserip='..ip)..' --data-urlencode '..quote('nasip='..nas)..' --data-urlencode '..quote('mac='..mac)..' --data-urlencode wlanacname='
 local ok,err=fetch(base..'/zportal/loginForWeb',src..'/capture-page',args)
 page=read(src..'/capture-page');source='fresh page with current WAN parameters'
 if not ok then report[#report+1]={url=base..'/zportal/loginForWeb',ok=false,error=err} end
end
local function normalize(path)
 local parts={};for v in path:gmatch('[^/]+') do if v=='..' then table.remove(parts) elseif v~='.' then parts[#parts+1]=v end end
 return '/'..table.concat(parts,'/')
end
local function absolute(ref,parent)
 ref=ref:gsub('&amp;','&'):gsub('^%s+',''):gsub('%s+$','')
 if ref:match('^data:') then return ref end
 if ref:sub(1,2)=='//' then ref='http:'..ref end
 if ref:match('^https?://') then return ref end
 if ref:match('^[%a]+:') then return '' end
 if ref:sub(1,1)=='/' then return base..normalize(ref) end
 local path=parent:sub(#base+1):gsub('[?#].*$',''):match('^(.*)/') or ''
 return base..normalize(path..'/'..ref)
end
local asset
local function css(text,parent,inAsset,depth)
 text=text:gsub('url%(%s*(["\039]?)(.-)%1%s*%)',function(_,ref)
  local value=asset(ref,parent,depth+1);if inAsset then value=value:gsub('^assets/','') end
  return 'url("'..value..'")'
 end)
 text=text:gsub('@import%s+(["\039])(.-)%1',function(_,ref)
  local value=asset(ref,parent,depth+1);if inAsset then value=value:gsub('^assets/','') end
  return '@import "'..value..'"'
 end)
 return text
end
asset=function(ref,parent,depth)
 local url=absolute(ref,parent)
 if url:match('^data:') then return url end
 if url:sub(1,#base+1)~=base..'/' or depth>4 then return '' end
 if cache[url]~=nil then return cache[url] end
 local ext=url:gsub('[?#].*$',''):match('%.([%w]+)$') or '';ext=ext:lower()
 if not ({css=true,png=true,jpg=true,jpeg=true,gif=true,svg=true,ico=true,woff=true,woff2=true,ttf=true,webp=true,bmp=true})[ext] then return '' end
 seq=seq+1;local name=string.format('%03d.%s',seq,ext);local path=dest..'/assets/'..name
 cache[url]='assets/'..name
 local ok,err=fetch(url,path)
 report[#report+1]={url=url,file=cache[url],ok=ok,error=not ok and err or nil}
 if not ok then fs.remove(path);cache[url]='';return '' end
 fs.chmod(path,'600')
 if ext=='css' then write(path,css(read(path),url,true,depth)) end
 return cache[url]
end
if page=='' then page='<!doctype html><meta charset="utf-8"><title>Portal unavailable</title><p>Portal could not be reached at capture time. See manifest.json.</p>' end
local parent=base..'/zportal/loginForWeb'
page=page:gsub('<[Ss][Cc][Rr][Ii][Pp][Tt][^>]*>.-</[Ss][Cc][Rr][Ii][Pp][Tt]%s*>','')
page=page:gsub('<[Bb][Aa][Ss][Ee][^>]*>','')
page=page:gsub('<[Mm][Ee][Tt][Aa][^>]*>',function(tag) if tag:lower():find('http%-equiv') and tag:lower():find('refresh') then return '' end;return tag end)
page=page:gsub('<[^>]+>',function(tag)
 tag=tag:gsub('%s+[Oo][Nn][%w_-]+%s*=%s*(["\039]).-%1','')
 tag=tag:gsub('%s+integrity%s*=%s*(["\039]).-%1','')
 tag=tag:gsub('%s+srcset%s*=%s*(["\039]).-%1','')
 tag=tag:gsub('([Vv][Aa][Ll][Uu][Ee]%s*=%s*)(["\039]).-%2','%1""')
 tag=tag:gsub('([Aa][Cc][Tt][Ii][Oo][Nn]%s*=%s*)(["\039]).-%2','%1"#"')
 local lower=tag:lower()
 tag=tag:gsub('([Ss][Rr][Cc]%s*=%s*)(["\039])(.-)%2',function(prefix,_,ref) return prefix..'"'..asset(ref,parent,0)..'"' end)
 tag=tag:gsub('([Hh][Rr][Ee][Ff]%s*=%s*)(["\039])(.-)%2',function(prefix,_,ref) return prefix..'"'..(lower:match('^<link') and asset(ref,parent,0) or '#')..'"' end)
 tag=tag:gsub('([Ss][Tt][Yy][Ll][Ee]%s*=%s*)(["\039])(.-)%2',function(prefix,q,v) return prefix..q..css(v,parent,false,0)..q end)
 if lower:match('^<input[%s>]') or lower:match('^<button[%s>]') or lower:match('^<select[%s>]') then tag=tag:gsub('>$',' disabled>') end
 return tag
end)
page=page:gsub('(<style[^>]*>)(.-)(</style>)',function(a,b,c) return a..css(b,parent,false,0)..c end)
for _,path in ipairs({'/etc/portal-autologin/password','/etc/portal-autologin/username'}) do
 local secret=read(path);if #secret>3 then page=page:gsub(secret:gsub('([^%w])','%%%1'),'[REDACTED]') end
end
write(dest..'/original.html',page)
local stamp=read(src..'/http-login-submit.meta'):match('start_utc=([^%s]+)') or os.date('!%Y-%m-%dT%H:%M:%SZ')
local http=read(src..'/http-login-submit.headers'):match('HTTP/%S+%s+(%d+)')
local resultPage=renderRecord(page,read(src..'/result.json'),stamp,http)
for _,path in ipairs({'/etc/portal-autologin/password','/etc/portal-autologin/username'}) do
 local secret=read(path);if #secret>3 then resultPage=resultPage:gsub(secret:gsub('([^%w])','%%%1'),'[REDACTED]') end
end
write(dest..'/index.html',resultPage)
write(dest..'/manifest.json',json.stringify({captured_at=os.date('!%Y-%m-%dT%H:%M:%SZ'),source=source,bytes_fetched=total,resources=report,static_only=true,authentication_response_panel=true,login_submitted=false,time_budget_seconds=45}))
write(dest..'/README.txt','Open index.html together with assets/. Static HTML/CSS/images snapshot. index.html adds the recorded authentication result; original.html retains the static page alone. The added result panel is not an original browser screenshot. JavaScript and authentication disabled. Missing resources are listed in manifest.json. A real server error page is preserved when returned. Times UTC.\n')
print('Offline page captured: '..dest)
