#!/bin/sh
# kcd.sh MODE - KittyCat daemon, inetd style: systemd starts one copy per connection and wires the
# socket to stdin/stdout. It speaks just enough HTTP/1.0. Everything runs in its own process, so the
# tablet UI is never blocked by it.
#
#   MODE=local  127.0.0.1:8750  used by the KittyCat app, no token, full power
#   MODE=share  0.0.0.0:8751    opt-in, every request needs the token (/home/root/kittycat/token),
#                               only screen, library, and the exports/import/screenshots folders
#
# Screen endpoints:  /stream (viewer page)  /screen.bmp (gzip, any browser/img tag)  /screen.raw.gz  /fbinfo
# Library endpoints: /docs  /docs/pdf?id=  /docs/upload?name=  (POST body = the file)
MODE=${1:-local}
KC=${KC_HOME:-/home/root/kittycat}   # the overrides are for tests
WEB=${KC_WEB:-http://10.11.99.1}
LIB=${KC_LIB:-/home/root/.local/share/remarkable/xochitl}
TMP=${KC_TMP:-/tmp/kc}; mkdir -p "$TMP"
PATH=$KC:/home/root/xovi:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin

# ---------------------------------------------------------------- http helpers
hdr() { # status ctype [extra header]...
    printf 'HTTP/1.0 %s\r\nContent-Type: %s\r\nConnection: close\r\nCache-Control: no-store\r\nAccess-Control-Allow-Origin: *\r\n' "$1" "$2"
    shift 2
    for h in "$@"; do printf '%s\r\n' "$h"; done
    printf '\r\n'
}
reply() { hdr "$1" "$2"; printf '%s' "$3"; exit 0; }
json()  { hdr "200 OK" "application/json"; printf '%s' "$1"; exit 0; }
deny()  { reply "$1" "text/plain" "$2
"; }
jesc()  { printf '%s' "$1" | tr -d '\r' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/	/\\t/g' | awk 'BEGIN{ORS="\\n"} {print}' | sed 's/\\n$//'; }
urldec() { printf '%b' "$(printf '%s' "$1" | sed -e 's/+/ /g' -e 's/%\([0-9A-Fa-f][0-9A-Fa-f]\)/\\x\1/g')"; }
q() { # query parameter by name, url-decoded
    v=$(printf '%s' "$query" | tr '&' '\n' | sed -n "s/^$1=//p" | sed -n 1p)
    urldec "$v"
}

# ---------------------------------------------------------------- parse the request
read -r reqline || exit 0
reqline=$(printf '%s' "$reqline" | tr -d '\r')
method=${reqline%% *}
rest=${reqline#* }
target=${rest%% *}
path=${target%%\?*}
query=""
case $target in *\?*) query=${target#*\?};; esac
clen=0; tokhdr=""; expect=""
while read -r h; do
    h=$(printf '%s' "$h" | tr -d '\r')
    [ -z "$h" ] && break
    case $h in
        [Cc]ontent-[Ll]ength:*) clen=$(printf '%s' "${h#*:}" | tr -d ' ');;
        [Xx]-[Kk][Cc]-[Tt]oken:*) tokhdr=$(printf '%s' "${h#*:}" | tr -d ' ');;
        [Ee]xpect:*) expect=1;;
    esac
done
[ "$method" = OPTIONS ] && { hdr "204 No Content" text/plain "Access-Control-Allow-Headers: *" "Access-Control-Allow-Methods: GET, POST"; exit 0; }

# ---------------------------------------------------------------- auth
[ -s "$KC/token" ] || { umask 077; dd if=/dev/urandom bs=48 count=1 2>/dev/null | base64 | tr -dc 'A-Za-z0-9' | cut -c1-24 > "$KC/token"; }
TOKEN=$(cat "$KC/token")
[ -n "$TOKEN" ] || deny "500 Error" "token generation failed"
if [ "$MODE" = share ]; then
    given=$(q t); [ -n "$given" ] || given=$tokhdr
    [ "$given" = "$TOKEN" ] || deny "401 Unauthorized" "token required: add ?t=<token> (shown in KittyCat > Screen)"
    case $path in
        /|/stream|/screen.bmp|/screen.raw.gz|/fbinfo|/status|/docs|/docs/pdf|/docs/upload|/ls|/get) ;;
        *) deny "403 Forbidden" "not available on the shared port" ;;
    esac
fi
local_only() { [ "$MODE" = local ] || deny "403 Forbidden" "local only"; }

# files reachable remotely: only these folders
share_ok() { # path
    [ "$MODE" = local ] && return 0
    r=$(realpath "$1" 2>/dev/null) || return 1
    case $r in /home/root/exports|/home/root/exports/*|/home/root/import|/home/root/import/*|/home/root/screenshots|/home/root/screenshots/*) return 0;; esac
    return 1
}

body() { # read the POST body into file $1 (binary safe, bounded)
    [ "$clen" -gt 0 ] 2>/dev/null || { : > "$1"; return; }
    [ "$clen" -le 209715200 ] || deny "413 Too Large" "max 200 MB"
    [ -n "$expect" ] && printf 'HTTP/1.1 100 Continue\r\n\r\n'
    dd bs="$clen" count=1 iflag=fullblock of="$1" 2>/dev/null
}

# ---------------------------------------------------------------- screen
fbcfg() { # sets FB_ADDR FB_W FB_H FB_BPL FB_PID (cached per xochitl pid)
    FB_PID=$(pidof xochitl | cut -d' ' -f1)
    [ -n "$FB_PID" ] || deny "503 Service Unavailable" "xochitl is not running"
    c="$TMP/fb.$FB_PID"
    if [ ! -s "$c" ]; then
        rm -f "$TMP"/fb.*
        r=$( (sleep 0.1; timeout 2 sh -c "echo '>eframebuffer-spy\$getConfigString:' > /run/xovi-mb") >/dev/null 2>&1 &
             timeout 3 cat /run/xovi-mb-out 2>/dev/null | sed -n 1p)
        case $r in 0x*,*,*,*,*,*) printf '%s\n' "$r" > "$c";; *) rm -f "$c"; deny "503 Service Unavailable" "framebuffer-spy is not active (enable it in KittyCat > Extensions)";; esac
    fi
    IFS=, read -r a FB_W FB_H t FB_BPL r < "$c"
    FB_ADDR=$((a))
}
fbdump() { # raw framebuffer region, page aligned: [FB_OFF junk bytes][frame]
    pg=4096
    FB_OFF=$((FB_ADDR % pg))
    n=$(( (FB_OFF + FB_BPL * FB_H + pg - 1) / pg ))
    dd if=/proc/$FB_PID/mem bs=$pg skip=$((FB_ADDR / pg)) count=$n 2>/dev/null
}
le32() { printf "\\x$(printf %02x $(( $1 & 255 )))\\x$(printf %02x $(( ($1 >> 8) & 255 )))\\x$(printf %02x $(( ($1 >> 16) & 255 )))\\x$(printf %02x $(( ($1 >> 24) & 255 )))"; }
le16() { printf "\\x$(printf %02x $(( $1 & 255 )))\\x$(printf %02x $(( ($1 >> 8) & 255 )))"; }

screen_bmp() { # top-down 32 bit BMP, width = stride/4 (the last 12 px of each row are padding), gzip encoded
    fbcfg
    off=$((FB_ADDR % 4096)); w=$((FB_BPL / 4)); size=$((FB_BPL * FB_H))
    hdr "200 OK" "image/bmp" "Content-Encoding: gzip"
    { printf 'BM'; le32 $((54 + off + size)); le32 0; le32 $((54 + off))
      le32 40; le32 $w; le32 $((0 - FB_H)); le16 1; le16 32; le32 0; le32 $size; le32 2835; le32 2835; le32 0; le32 0
      fbdump; } | gzip -1
    exit 0
}

# ---------------------------------------------------------------- library
# One folder of the library ("" = My files), with the names the USB web interface uses. It is read from
# xochitl's own files, so that the interface can stay off. Names are copied as the JSON strings they are.
library() {
    ls "$LIB" 2>/dev/null | sed -n 's/\.metadata$//p' | awk -v dir="$LIB" -v want="$1" '
        function str(key) { # the JSON string after "key":
            if (!match(text, "\"" key "\"[ \t]*:[ \t]*\"([^\"\\\\]|\\\\.)*\"")) return "\"\""
            s = substr(text, RSTART, RLENGTH); sub("^\"" key "\"[ \t]*:[ \t]*", "", s); return s
        }
        function slurp(file) { text = ""; while ((getline line < file) > 0) text = text line " "; close(file) }
        BEGIN { printf "[" }
        {
            slurp(dir "/" $0 ".metadata")
            if (text ~ /"deleted"[ \t]*:[ \t]*true/ || str("parent") != "\"" want "\"") next
            type = str("type"); name = str("visibleName")
            if (type != "\"CollectionType\"" && type != "\"DocumentType\"") next
            printf "%s{\"ID\":\"%s\",\"Parent\":\"%s\",\"Type\":%s,\"VissibleName\":%s", (n++ ? "," : ""), $0, want, type, name
            if (type == "\"DocumentType\"") { slurp(dir "/" $0 ".content"); printf ",\"fileType\":%s", str("fileType") }
            printf "}"
        }
        END { printf "]" }'
}

# ---------------------------------------------------------------- status
status() {
    os=$(sed -n 's/^IMG_VERSION="\(.*\)"/\1/p' /etc/os-release)
    up=$(cut -d. -f1 /proc/uptime)
    mem=$(awk '/MemTotal/{t=$2}/MemAvailable/{a=$2}END{printf "%d/%d",(t-a)/1024,t/1024}' /proc/meminfo)
    disk=$(df -h /home | tail -n 1 | awk '{print $(NF-3)" used, "$(NF-2)" free"}')
    # the markers have batteries too (type Wireless), and their names come first
    bat=$(for d in /sys/class/power_supply/*; do
              [ "$(cat "$d/type" 2>/dev/null)" = Battery ] && cat "$d/capacity" 2>/dev/null
          done | sed -n 1p)
    ips=$(ip -4 addr | awk '/^[0-9]+:/{i=$2} /inet /{print i" "$2}' | grep -v '^lo' | tr '\n' ' ')
    xovi=off; mount | grep -q 'xochitl.service.d' && xovi=on
    sw=$(systemctl is-active dropbear-wlan.socket); su=$(systemctl is-active dropbear-usb0.socket)
    rw=ro; grep -q ' / ext4 rw' /proc/mounts && rw=rw
    web=off; grep -q ':0050 ' /proc/net/tcp && web=on
    shr=$(systemctl is-active kcd-share.socket)
    fb=off; [ -n "$(ls "$TMP"/fb.* 2>/dev/null)" ] && fb=on
    json "{\"os\":\"$os\",\"uptime\":$up,\"mem\":\"$mem\",\"disk\":\"$(jesc "$disk")\",\"battery\":\"$bat\",\"ips\":\"$(jesc "$ips")\",\"xovi\":\"$xovi\",\"sshWifi\":\"$sw\",\"sshUsb\":\"$su\",\"rootfs\":\"$rw\",\"web\":\"$web\",\"share\":\"$shr\",\"fb\":\"$fb\"}"
}

# ---------------------------------------------------------------- routes
case $path in
/)
    hdr "200 OK" "text/html"
    t=$(q t)
    cat <<EOF
<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width"><title>KittyCat</title>
<body style="font:16px sans-serif;margin:2em;max-width:42em"><h2>=^..^= KittyCat on $(hostname)</h2><ul>
<li><a href="/stream?t=$t">/stream</a> live screen</li>
<li><a href="/screen.bmp?t=$t">/screen.bmp</a> one frame (gzip BMP) &middot; <a href="/screen.raw.gz?t=$t">/screen.raw.gz</a> raw &middot; <a href="/fbinfo?t=$t">/fbinfo</a></li>
<li><a href="/status?t=$t">/status</a></li>
<li><a href="/docs?t=$t">/docs</a> library JSON &middot; /docs/pdf?id=UUID export &middot; POST /docs/upload?name=x.pdf</li>
</ul></body>
EOF
    exit 0;;

/stream)
    hdr "200 OK" "text/html"
    t=$(q t)
    cat <<EOF
<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>Paper Pro live</title>
<style>html,body{margin:0;background:#222;height:100%;overflow:hidden}
#w{height:100vh;display:flex;justify-content:center}
#c{height:100vh;max-width:100vw;object-fit:contain}
#s{position:fixed;top:6px;left:8px;color:#fff;font:13px sans-serif;background:#0008;padding:2px 6px}</style>
<div id=w><canvas id=c></canvas></div><div id=s>connecting...</div>
<script>
const T="$t", cv=document.getElementById('c'), cx=cv.getContext('2d'), st=document.getElementById('s');
let n=0, t0=performance.now();
async function loop(){
  try{
    const r=await fetch('/screen.bmp?t='+encodeURIComponent(T)+'&n='+(n++),{cache:'no-store'});
    if(!r.ok) throw new Error(r.status+' '+await r.text());
    const b=await createImageBitmap(await r.blob());
    const w=Math.round(b.width*1620/1632)||b.width;       // last 12 px of each row are stride padding
    if(cv.width!==w){cv.width=w;cv.height=b.height}
    cx.drawImage(b,0,0,w,b.height,0,0,w,b.height);
    st.textContent=(n/((performance.now()-t0)/1000)).toFixed(1)+' fps';
  }catch(e){st.textContent=String(e);await new Promise(r=>setTimeout(r,1500))}
  setTimeout(loop,50);
}
loop();
</script>
EOF
    exit 0;;

/screen.bmp)     screen_bmp;;
/screen.raw.gz)  fbcfg; hdr "200 OK" "application/octet-stream" "X-KC-FB: addr=$FB_ADDR offset=$((FB_ADDR % 4096)) width=$FB_W height=$FB_H bpl=$FB_BPL format=BGRX"; fbdump | gzip -1; exit 0;;
/fbinfo)         fbcfg; json "{\"address\":$FB_ADDR,\"offset\":$((FB_ADDR % 4096)),\"width\":$FB_W,\"height\":$FB_H,\"bytesPerLine\":$FB_BPL,\"format\":\"BGRX (QImage::Format_RGB32)\",\"pid\":$FB_PID}";;
/status)         status;;

# ---- files (local: anywhere; share: exports/import/screenshots only)
/ls)
    d=$(q path); [ -n "$d" ] || d=/home/root
    share_ok "$d" || deny "403 Forbidden" "not shared"
    cd -- "$d" 2>/dev/null || json "{\"error\":\"cannot open $(jesc "$d")\"}"
    cwd=$(pwd)
    items=$(ls -lAp 2>/dev/null | awk '
        NR==1 && /^total/ {next}
        { t=substr($1,1,1); name=$9; for(i=10;i<=NF;i++) name=name" "$i; link="";
          k=index(name," -> "); if(k>0){link=substr(name,k+4); name=substr(name,1,k-1)}
          dir=(t=="d"||substr(name,length(name),1)=="/"); sub(/[\/@*]$/,"",name);
          gsub(/\\/,"\\\\",name); gsub(/"/,"\\\"",name); gsub(/\\/,"\\\\",link); gsub(/"/,"\\\"",link);
          printf "%s{\"n\":\"%s\",\"d\":%s,\"s\":%s,\"l\":\"%s\"}", (c++?",":""), name, (dir?"true":"false"), $5+0, link }')
    json "{\"path\":\"$(jesc "$cwd")\",\"items\":[$items]}";;

/get)
    f=$(q path); share_ok "$f" || deny "403 Forbidden" "not shared"
    [ -f "$f" ] || deny "404 Not Found" "no such file"
    hdr "200 OK" "application/octet-stream" "Content-Disposition: attachment; filename=\"$(basename "$f")\""
    cat "$f"; exit 0;;

/cat)   local_only
    f=$(q path); [ -f "$f" ] || deny "404 Not Found" "no such file"
    max=$(q max); [ -n "$max" ] || max=24000
    hdr "200 OK" "text/plain; charset=utf-8"
    dd if="$f" bs=1 count="$max" 2>/dev/null | tr -c ' -~\n\t' '.'; exit 0;;

/put)   local_only
    f=$(q path); [ -n "$f" ] || deny "400 Bad Request" "path required"
    body "$TMP/put.$$"; mv -f "$TMP/put.$$" "$f" 2>/dev/null || cp -f "$TMP/put.$$" "$f"; rm -f "$TMP/put.$$"
    json "{\"ok\":true,\"bytes\":$(wc -c < "$f")}";;

/op)    local_only
    op=$(q op); a=$(q a); b=$(q b)
    case $a in ""|/|/home|/home/root|/usr|/etc|/var|/bin|/sbin|/lib|/dev|/proc|/sys|/boot|/data|/run) [ "$op" = mkdir ] || [ "$op" = touch ] || deny "403 Forbidden" "protected path" ;; esac
    case $op in
        mv) r=$(mv -- "$a" "$b" 2>&1);;
        cp) r=$(cp -a -- "$a" "$b" 2>&1);;
        rm) r=$(rm -rf -- "$a" 2>&1);;
        mkdir) r=$(mkdir -p -- "$a" 2>&1);;
        touch) r=$(: > "$a" 2>&1);;
        *) deny "400 Bad Request" "unknown op";;
    esac
    json "{\"ok\":$([ -z "$r" ] && echo true || echo false),\"msg\":\"$(jesc "$r")\"}";;

/exec)  local_only
    # POST body = command line; ?cwd= working directory. One shell, one run, reports where it ended up.
    body "$TMP/exec.$$"; cmdline=$(cat "$TMP/exec.$$"); rm -f "$TMP/exec.$$"
    cwd=$(q cwd); [ -d "$cwd" ] || cwd=/home/root
    printf '%s' "$cmdline" > "$TMP/cmd.$$"
    o=$(timeout 25 /bin/sh -c "cd \"\$1\" 2>/dev/null; . \"\$2\" </dev/null 2>&1; echo; echo @@CWD@@\$(pwd)" sh "$cwd" "$TMP/cmd.$$"); rm -f "$TMP/cmd.$$"
    newcwd=$(printf '%s\n' "$o" | sed -n 's/^@@CWD@@//p' | sed -n '$p')
    o=$(printf '%s\n' "$o" | sed '/^@@CWD@@/d' | sed -e 's/\x1b\[[0-9;?]*[ -\/]*[@-~]//g')
    json "{\"out\":\"$(jesc "$o")\",\"cwd\":\"$(jesc "${newcwd:-$cwd}")\"}";;

# ---- library through xochitl's own USB web interface
/docs)
    id=$(q id); case $id in *[!0-9a-fA-F-]*) deny "400 Bad Request" "bad id";; esac
    json "$(library "$id")";;

/docs/pdf)
    id=$(q id); case $id in ""|*[!0-9a-fA-F-]*) deny "400 Bad Request" "bad id";; esac
    nm=$(q name); [ -n "$nm" ] || nm=$id; nm=$(printf '%s' "$nm" | tr -c 'A-Za-z0-9._ -' '_')
    hdr "200 OK" "application/pdf" "Content-Disposition: attachment; filename=\"$nm.pdf\""
    wget -q -T 120 -O - "$WEB/download/$id/pdf"; exit 0;;

/docs/export)   local_only
    id=$(q id); case $id in ""|*[!0-9a-fA-F-]*) deny "400 Bad Request" "bad id";; esac
    nm=$(q name); [ -n "$nm" ] || nm=$id; nm=$(printf '%s' "$nm" | tr -c 'A-Za-z0-9._ -' '_')
    mkdir -p /home/root/exports; dest="/home/root/exports/$nm.pdf"
    wget -q -T 120 -O "$dest" "$WEB/download/$id/pdf" 2>/dev/null
    if [ -s "$dest" ] && dd if="$dest" bs=1 count=4 2>/dev/null | grep -q PDF; then
        json "{\"ok\":true,\"path\":\"$(jesc "$dest")\",\"bytes\":$(wc -c < "$dest")}"
    else rm -f "$dest"; json "{\"ok\":false,\"msg\":\"export failed (is the USB web interface on?)\"}"; fi;;

/docs/upload)
    nm=$(q name | tr -c 'A-Za-z0-9._ -' '_'); case $nm in *.pdf|*.PDF|*.epub|*.EPUB) ;; *) deny "400 Bad Request" "name must end in .pdf or .epub";; esac
    d="$TMP/up.$$"; mkdir -p "$d"; body "$d/$nm"
    r=$(kc-import.sh "$d/$nm" "$(q folder)" 2>&1); rm -rf "$d"
    json "{\"msg\":\"$(jesc "$(printf '%s' "$r" | tail -n 1)")\"}";;

/docs/import)   local_only
    nm=$(q name); r=$(kc-import.sh "/home/root/import/$nm" "$(q folder)" 2>&1)
    json "{\"msg\":\"$(jesc "$(printf '%s' "$r" | tail -n 1)")\"}";;

# ---- app launcher / system control (local only)
/apps)  local_only
    items=""
    for d in /home/root/xovi/exthome/appload/*/; do
        [ -f "$d/manifest.json" ] || continue
        id=$(sed -n 's/.*"id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$d/manifest.json" | sed -n 1p)
        nm=$(sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$d/manifest.json" | sed -n 1p)
        items="$items${items:+,}{\"id\":\"$(jesc "$id")\",\"name\":\"$(jesc "$nm")\",\"kind\":\"appload\"}"
    done
    for d in /home/root/xovi/exthome/appload/*/; do
        [ -f "$d/external.manifest.json" ] || continue
        nm=$(sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$d/external.manifest.json" | sed -n 1p)
        items="$items${items:+,}{\"id\":\"external::$(jesc "$(basename "$d")")\",\"name\":\"$(jesc "$nm")\",\"kind\":\"external\"}"
    done
    json "[$items]";;

/svc)   local_only
    # name: wifi | usb | rootfs | share | web ; on: 1|0
    n=$(q name); on=$(q on)
    case $n in
        wifi)   if [ "$on" = 1 ]; then mkdir -p /data/internal; : > /data/internal/rm_enable_ssh_wifi_marker; r=$(systemctl start dropbear-wlan.socket 2>&1)
                else rm -f /data/internal/rm_enable_ssh_wifi_marker; r=$(systemctl stop dropbear-wlan.socket 2>&1); fi
                [ -z "$r" ] && { systemctl is-active dropbear-wlan.socket >/dev/null && r="SSH over Wi-Fi is on" || r="SSH over Wi-Fi is off"; };;
        usb)    [ "$on" = 1 ] && r=$(systemctl start dropbear-usb0.socket 2>&1) || r=$(systemctl stop dropbear-usb0.socket 2>&1);;
        rootfs) [ "$on" = 1 ] && r=$(mount -o remount,rw / 2>&1) || r=$(mount -o remount,ro / 2>&1);;
        share)  [ "$on" = 1 ] && r=$(kc-start.sh share-on 2>&1) || r=$(kc-start.sh share-off 2>&1);;
        *) deny "400 Bad Request" "unknown service";;
    esac
    json "{\"msg\":\"$(jesc "$r")\"}";;

/ext)   local_only
    # list, or ?name=x.so&on=1|0 (core extensions are refused)
    A=/home/root/xovi/extensions.d; I=/home/root/xovi/inactive-extensions
    n=$(q name); on=$(q on)
    if [ -n "$n" ]; then
        case $n in */*|*..*) deny "400 Bad Request" "bad name";; appload.so|qt-resource-rebuilder.so|qt-command-executor.so|xovi-message-broker.so) deny "403 Forbidden" "core extension";; esac
        if [ "$on" = 1 ]; then cp -f "$I/$n" "$A/$n" && chmod 755 "$A/$n"; else mv -f "$A/$n" "$I/$n"; fi
    fi
    items=""
    for f in $(ls "$A" 2>/dev/null); do
        core=false; case $f in appload.so|qt-resource-rebuilder.so|qt-command-executor.so|xovi-message-broker.so) core=true;; esac
        items="$items${items:+,}{\"name\":\"$f\",\"active\":true,\"core\":$core}"
    done
    for f in $(ls "$I" 2>/dev/null); do [ -f "$A/$f" ] || items="$items${items:+,}{\"name\":\"$f\",\"active\":false,\"core\":false}"; done
    json "[$items]";;

/power) local_only
    a=$(q act)
    case $a in
        restart-ui) setsid sh -c 'sleep 1; /home/root/xovi/start' </dev/null >/dev/null 2>&1 &;;
        stock-ui)   setsid sh -c 'sleep 1; /home/root/xovi/stock' </dev/null >/dev/null 2>&1 &;;
        reboot)     setsid sh -c 'sleep 1; reboot' </dev/null >/dev/null 2>&1 &;;
        poweroff)   setsid sh -c 'sleep 1; poweroff' </dev/null >/dev/null 2>&1 &;;
        *) deny "400 Bad Request" "unknown action";;
    esac
    json "{\"ok\":true}";;

/token) local_only
    json "{\"token\":\"$TOKEN\"}";;

# ---- offline assistant (llama.cpp server on 127.0.0.1:8080, started on demand, stopped to free RAM)
/llm)   local_only
    L=/home/root/kittycat/llm; inst=no; [ -x "$L/llama-server" ] && [ -s "$L/model.gguf" ] && inst=yes
    run=no; systemctl is-active --quiet kc-llm && run=yes
    ready=no; [ "$run" = yes ] && wget -q -T 2 -O - http://127.0.0.1:8080/health 2>/dev/null | grep -q ok && ready=yes
    mem=$(awk '/MemAvailable/{printf "%d",$2/1024}' /proc/meminfo)
    mn=""; [ -f "$L/model.name" ] && mn=$(cat "$L/model.name")
    json "{\"installed\":\"$inst\",\"running\":\"$run\",\"ready\":\"$ready\",\"freeMB\":$mem,\"model\":\"$(jesc "$mn")\"}";;

/llm/act)   local_only
    L=/home/root/kittycat/llm; a=$(q a)
    case $a in
        start)
            [ -x "$L/llama-server" ] && [ -s "$L/model.gguf" ] || deny "404 Not Found" "assistant not installed"
            systemctl is-active --quiet kc-llm || systemd-run --unit=kc-llm --collect --setenv=HOME=/home/root --setenv=LLAMA_CACHE=/tmp --working-directory="$L" --property=MemoryMax=1150M --property=Nice=5 \
                "$L/llama-server" -m "$L/model.gguf" -c 2048 -t 4 --host 127.0.0.1 --port 8080 --no-webui >/dev/null 2>&1
            r="starting";;
        stop) systemctl stop kc-llm 2>&1; r="stopped";;
        *) deny "400 Bad Request" "unknown action";;
    esac
    json "{\"msg\":\"$r\"}";;

/llm/chat)  local_only
    # POST body = OpenAI-style chat request JSON; forwarded to the local server
    body "$TMP/llm.$$"
    hdr "200 OK" "application/json"
    timeout 280 wget -q -T 280 -O - --header "Content-Type: application/json" --post-file "$TMP/llm.$$" http://127.0.0.1:8080/v1/chat/completions 2>/dev/null
    rm -f "$TMP/llm.$$"; exit 0;;

# ---- text-mode web browser (page fetched and flattened to text by kc-web.sh)
/web)   local_only
    u=$(q url); case $u in http://*|https://*) ;; *) deny "400 Bad Request" "http(s) url required";; esac
    hdr "200 OK" "application/json"; timeout 40 kc-web.sh "$u"; exit 0;;

# ---- SmartKitten (platform integration: poller, handle, send)
/kitten)    local_only
    h=$(cat /home/root/kitten-handle 2>/dev/null)
    api=$(sed -n 's/^KITTEN_DIRECT_API=//p' /home/root/kitten.env 2>/dev/null | sed -n 1p)
    [ -n "$api" ] || api="https://smartkitten.net/remarkable-api"
    poll=$(systemctl is-active kitten-poll)
    lg=$(journalctl -u kitten-poll -n 6 --no-pager -o cat 2>/dev/null | tail -n 6)
    boot=off; [ -f /home/root/kittycat/kitten-autostart ] && boot=on
    json "{\"handle\":\"$(jesc "$h")\",\"api\":\"$(jesc "$api")\",\"poll\":\"$poll\",\"boot\":\"$(jesc "$boot")\",\"log\":\"$(jesc "$lg")\"}";;

/kitten/act)    local_only
    a=$(q a)
    case $a in
        start) r=$(/home/root/kitten-poll.sh start 2>&1);;
        stop)  r=$(/home/root/kitten-poll.sh stop 2>&1);;
        once)  r=$(timeout 90 /home/root/kitten-poll.sh once 2>&1);;
        auto-on)  : > /home/root/kittycat/kitten-autostart; r="poller will start with KittyCat";;
        auto-off) rm -f /home/root/kittycat/kitten-autostart; r="autostart off";;
        handle) r=$(timeout 40 /home/root/kitten-poll.sh handle 2>&1);;
        send)  id=$(q id); case $id in ""|*[!0-9a-fA-F-]*) deny "400 Bad Request" "bad id";; esac
               r=$(timeout 150 /home/root/send_open_document.sh "$id" 2>&1);;
        *) deny "400 Bad Request" "unknown action";;
    esac
    json "{\"msg\":\"$(jesc "$(printf '%s' "$r" | tail -n 4)")\"}";;

# ---- SmartKitten app: account, projects, uploads
/sk/*)  local_only
    . "$KC/sk-api.sh";;

# ---- self-update from GitHub releases (kc-update.sh)
/update)    local_only
    U=$KC/update; f() { sed -n "s/^$1=//p" "$2" 2>/dev/null | sed -n 1p; }
    prev=no; [ -f "$U/prev/list" ] && prev=yes
    json "{\"version\":\"$(jesc "$(f version "$KC/VERSION")")\",\"latest\":\"$(jesc "$(f version "$U/latest.txt")")\",\"notes\":\"$(jesc "$(f notes "$U/latest.txt")")\",\"state\":\"$(jesc "$(f state "$U/status")")\",\"msg\":\"$(jesc "$(f msg "$U/status")")\",\"prev\":\"$prev\"}";;

/update/act)    local_only
    # its own unit, so it outlives this connection and a restart of the UI
    a=$(q a); case $a in check|apply|rollback) ;; *) deny "400 Bad Request" "unknown action";; esac
    r=$(systemd-run --unit=kc-update --collect "$KC/kc-update.sh" "$a" 2>&1) && json "{\"ok\":true}"
    json "{\"ok\":false,\"msg\":\"$(jesc "$(printf '%s' "$r" | tail -n 1)")\"}";;

# ---- task manager (Oxide's erode/decay equivalent)
/ps)    local_only
    items=""
    for d in /proc/[0-9]*; do
        p=${d#/proc/}
        c=$(cat "$d/comm" 2>/dev/null) || continue
        [ -r "$d/statm" ] || continue
        set -- $(cat "$d/statm" 2>/dev/null); [ -n "$2" ] || continue
        [ "$2" -gt 0 ] 2>/dev/null || continue
        printf '%s %s %s\n' "$((${2} * 4))" "$p" "$c"
    done | sort -rn | sed -n 1,60p | awk '{printf "%s{\"pid\":%s,\"rss\":%s,\"name\":\"%s\"}", (n++?",":""), $2, $1, $3}' > "$TMP/ps.$$"
    json "[$(cat "$TMP/ps.$$")]";;

/kill)  local_only
    pid=$(q pid); sig=$(q sig); case $pid in ""|*[!0-9]*) deny "400 Bad Request" "bad pid";; esac
    [ "$pid" -gt 1 ] || deny "403 Forbidden" "protected"
    [ "$pid" != "$$" ] || deny "403 Forbidden" "that is me"
    case $sig in 9|15|1|STOP|CONT) ;; *) sig=15;; esac
    r=$(kill -$sig "$pid" 2>&1); json "{\"ok\":$([ -z "$r" ] && echo true || echo false),\"msg\":\"$(jesc "$r")\"}";;

/svcs)  local_only
    n=$(q name); act=$(q act)
    if [ -n "$n" ]; then
        case $n in *[!A-Za-z0-9_.@:-]*|"") deny "400 Bad Request" "bad name";; esac
        case $n in dropbear*|systemd*|dbus*|kcd*) deny "403 Forbidden" "protected service";; esac
        case $act in start|stop|restart) r=$(systemctl "$act" "$n" 2>&1);; *) deny "400 Bad Request" "bad action";; esac
    fi
    items=$(systemctl list-units --type=service --no-legend --plain --no-pager 2>/dev/null | grep -v 'dropbear@' | awk '{n=$1; sub(/\.service$/,"",n); printf "%s{\"n\":\"%s\",\"a\":\"%s\",\"s\":\"%s\"}", (c++?",":""), n, $3, $4}')
    json "{\"msg\":\"$(jesc "$r")\",\"items\":[$items]}";;

/logs)  local_only
    u=$(q unit); n=$(q n); case $n in ""|*[!0-9]*) n=60;; esac; [ "$n" -le 400 ] || n=400
    case $u in *[!A-Za-z0-9_.@:-]*) deny "400 Bad Request" "bad unit";; esac
    hdr "200 OK" "text/plain; charset=utf-8"
    if [ -n "$u" ]; then journalctl -u "$u" -n "$n" --no-pager -o short 2>&1; else journalctl -n "$n" --no-pager -o short 2>&1; fi | tr -c ' -~\n' '.'
    exit 0;;

/shot)  local_only
    # save the current screen as BMP into /home/root/screenshots
    fbcfg; mkdir -p /home/root/screenshots
    f="/home/root/screenshots/shot-$(date +%Y%m%d-%H%M%S).bmp"
    off=$((FB_ADDR % 4096)); w=$((FB_BPL / 4)); size=$((FB_BPL * FB_H))
    { printf 'BM'; le32 $((54 + off + size)); le32 0; le32 $((54 + off))
      le32 40; le32 $w; le32 $((0 - FB_H)); le16 1; le16 32; le32 0; le32 $size; le32 2835; le32 2835; le32 0; le32 0
      fbdump; } > "$f"
    json "{\"ok\":true,\"path\":\"$f\",\"bytes\":$(wc -c < "$f")}";;

*) deny "404 Not Found" "unknown endpoint $path";;
esac
