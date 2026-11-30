#!/usr/bin/lua
local fs=require('nixio.fs'); local json=require('luci.jsonc')
local root='/root/portal-logs'
local function read(p) return fs.readfile(p) or '' end
local function write(p,s) fs.writefile(p,s); fs.chmod(p,'600') end
local function run(c) local f=io.popen(c);local s=f:read('*a');f:close();return s end
local state=json.parse(read('/tmp/portal-diag-state.json')) or {active=false,count=0}
if arg[1]=='need-full' then os.exit((not state.active or (state.count or 0)<2) and 0 or 1) end
local tmp=arg[1]; if not tmp or not tmp:match('^/tmp/portal%-autologin%.[%w]+$') then os.exit(1) end
local rc=tonumber(arg[2]) or 1; local now=os.time()
local function scrub(s)
 local secrets={read('/etc/portal-autologin/password'),read('/etc/portal-autologin/username')}
 for line in read(tmp..'/cookies'):gmatch('[^\n]+') do
  local v=line:match('\t([^\t]+)$'); if v then secrets[#secrets+1]=v end
 end
 for _,k in ipairs({'mac','url','nasip','wlanuserip','ssid','t'}) do secrets[#secrets+1]=read(tmp..'/form-'..k) end
 for _,v in ipairs(secrets) do if #v>3 then s=s:gsub(v:gsub('([^%w])','%%%1'), '[REDACTED]') end end
 s=s:gsub('([Ss]et%-[Cc]ookie:%s*[^=\r\n]+=)[^;\r\n]*','%1[REDACTED]')
 s=s:gsub('([Cc]ookie:)[^\r\n]*','%1 [REDACTED]')
 s=s:gsub('([?&][%w_%-]+=)[^&%s"<>]+','%1[REDACTED]')
 s=s:gsub('([Vv][Aa][Ll][Uu][Ee]%s*=%s*")[^"]*"','%1[REDACTED]"')
 s=s:gsub("([Vv][Aa][Ll][Uu][Ee]%s*=%s*')[^']*'","%1[REDACTED]'")
 return s
end
fs.mkdir(root); fs.chmod(root,'700')
local function event(msg)
 local path=root..'/events.log'; local st=fs.stat(path)
 if st and st.size>262144 then
  fs.remove(path..'.3');for i=2,1,-1 do fs.rename(path..'.'..i,path..'.'..(i+1)) end;fs.rename(path,path..'.1')
 end
 local f=assert(io.open(path,'a')); f:write(os.date('!%Y-%m-%dT%H:%M:%SZ',now)..' '..scrub(msg)..'\n');f:close();fs.chmod(path,'600')
end
local recoveredImmediately=rc==0 and read(tmp..'/network-anomaly')~=''
if rc==0 and not recoveredImmediately then
 if state.active then event('RECOVERED duration_seconds='..(now-state.start)..' checks='..state.count) end
 if state.active or not state.initialized then
  if not state.initialized and not state.active then event('MONITOR_STARTED online=true') end
  write('/tmp/portal-diag-state.json',json.stringify({active=false,count=0,initialized=true}))
 end
 os.exit(0)
end
local stage=read(tmp..'/stage'):gsub('%s+$','')
local response=json.parse(read(tmp..'/result.json')); if type(response)~='table' then response={} end
local msg='stage='..stage..' exit='..rc..' result='..tostring(response.result or 'missing')..' message='..tostring(response.message or ''):gsub('[\r\n]',' '):sub(1,1024)
if not state.active then state={active=true,count=0,start=now,last=0,initialized=true};event('OUTAGE_BEGIN '..msg) end
state.count=state.count+1
if state.count<=2 then
 local name=os.date('!%Y%m%dT%H%M%SZ',state.start)..'-'..state.count
 local dest=root..'/'..name;fs.mkdir(dest);fs.chmod(dest,'700')
 for _,name in ipairs({'probe','login.html','result.json','verify','wan.json','portal-extra.html','portal-extra.headers','portal-extra.error','portal-extra.meta','stage','request-summary'}) do
  local v=read(tmp..'/'..name); if #v>0 then write(dest..'/'..name,scrub(v:sub(1,524288))) end
 end
 for name in fs.dir(tmp) do
  if name:match('^http%-.+%.') then write(dest..'/'..name,scrub(read(tmp..'/'..name):sub(1,524288))) end
 end
 write(dest..'/summary.txt',scrub(msg)..'\nAll times UTC. Bodies capped at 512 KiB; credentials, cookie values and form values redacted.\n')
 write(dest..'/system.txt',run('date -u; uptime; df -h /overlay; ip -s link show eth1; ip route show; cat /proc/meminfo | head -5'))
 local capture=os.execute('/usr/bin/lua /usr/sbin/portal-page-capture '..tmp..' '..dest..'/page > '..dest..'/page-capture.log 2>&1')
 fs.chmod(dest..'/page-capture.log','600')
 if capture==0 then
  os.execute('tar -czf '..dest..'/page.tar.gz -C '..dest..'/page .')
  fs.chmod(dest..'/page.tar.gz','600')
 else event('PAGE_CAPTURE_INCOMPLETE '..dest) end
 event('SNAPSHOT '..dest..' '..msg);state.last=now
elseif now-(state.last or 0)>=900 then
 event('OUTAGE_CONTINUES duration_seconds='..(now-state.start)..' checks='..state.count..' '..msg);state.last=now
end
if recoveredImmediately then
 event('RECOVERED duration_seconds='..(now-state.start)..' checks='..state.count..' recovered_in_same_check=true')
 state={active=false,count=0,initialized=true}
end
write('/tmp/portal-diag-state.json',json.stringify(state))
-- Bound snapshots by both count and total disk consumption. No unrelated paths are touched.
local dirs={}
for name in fs.dir(root) do if name:match('^%d+T%d+Z%-%d+$') then dirs[#dirs+1]=name end end
table.sort(dirs)
local size=tonumber(run('du -sk /root/portal-logs'):match('^(%d+)')) or 0
while #dirs>20 or (size>32768 and #dirs>1) do
 local path=root..'/'..table.remove(dirs,1)
 local function removeTree(p)
  local st=fs.lstat(p)
  if st and st.type=='dir' then for name in fs.dir(p) do removeTree(p..'/'..name) end;fs.rmdir(p)
  else fs.remove(p) end
 end
 removeTree(path)
 size=tonumber(run('du -sk /root/portal-logs'):match('^(%d+)')) or 0
end
