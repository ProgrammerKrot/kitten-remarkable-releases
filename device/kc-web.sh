#!/bin/sh
# kc-web.sh URL - fetch a page and print it as JSON {url,title,lines[],links[]} (text-mode browser backend for KittyCat)
URL=$1
F=/tmp/kc/web.$$; mkdir -p /tmp/kc
wget -q -T 20 -U "KittyCat/2 text-browser" -O "$F" "$URL" 2>/dev/null
if [ ! -s "$F" ]; then rm -f "$F"; printf '{"url":"%s","title":"error","lines":["Could not load this page (no network, blocked, or not reachable)."],"links":[]}' "$URL"; exit 0; fi
tr '\r\t\n' '   ' < "$F" | sed -e 's/</\n</g' | awk -v base="$URL" '
function esc(s){ gsub(/[\001-\037\177]/," ",s); gsub(/\\/,"/",s); gsub(/"/,"\047",s); return s }
function dec(s){ gsub(/&nbsp;/," ",s); gsub(/&lt;/,"<",s); gsub(/&gt;/,">",s); gsub(/&quot;/,"\"",s); gsub(/&#39;|&apos;|&#x27;/,"\047",s); gsub(/&mdash;|&#8212;/,"-",s); gsub(/&ndash;|&#8211;/,"-",s); gsub(/&hellip;/,"...",s); gsub(/&amp;/,"\\&",s); return s }
function hexv(h,   a,b){ a=index("0123456789abcdef",tolower(substr(h,1,1)))-1; b=index("0123456789abcdef",tolower(substr(h,2,1)))-1; return a*16+b }
function urldec(s,   o,i,h){ gsub(/\+/," ",s); o=""; while((i=index(s,"%"))>0){ h=substr(s,i+1,2); o=o substr(s,1,i-1) sprintf("%c", hexv(h)); s=substr(s,i+3) } return o s }
function resolve(h,   d){
  if (h ~ /^https?:/) return h
  if (h ~ /^\/\//) return scheme ":" h
  if (h ~ /^\//) return origin h
  d=base; sub(/[?#].*$/,"",d); sub(/[^\/]*$/,"",d); if (d ~ /^https?:\/\/[^\/]*$/) d=d "/"
  return d h
}
function emit(l){ lines[nl++]=l }
function flush(   cut,i){
  gsub(/ +/," ",buf); sub(/^ /,"",buf); sub(/ $/,"",buf)
  if (buf=="") return
  while (length(buf) > 58) {
    cut=58; for(i=58;i>20;i--) if (substr(buf,i,1)==" ") { cut=i; break }
    emit(substr(buf,1,cut)); buf=substr(buf,cut+1); sub(/^ /,"",buf)
  }
  if (buf!="") emit(buf)
  buf=""
}
function blank(){ flush(); if (nl>0 && lines[nl-1]!="") emit("") }
BEGIN{ scheme=base; sub(/:.*/,"",scheme); origin=base; if (match(origin,/^https?:\/\/[^\/]*/)) origin=substr(origin,1,RLENGTH); skip=0; nl=0; nlk=0; buf="" }
{
  line=$0; text=line; tag=""
  if (substr(line,1,1)=="<") { e=index(line,">"); if (e==0) { tag=substr(line,2); text="" } else { tag=substr(line,2,e-2); text=substr(line,e+1) } }
  if (tag!="") {
    closing=(substr(tag,1,1)=="/"); name=tolower(tag); if (closing) name=substr(name,2); sub(/[ \/].*/,"",name); if (closing) name="/" name
    if (name=="script"||name=="style"||name=="noscript"||name=="svg"||name=="head") skip=1
    else if (name=="/script"||name=="/style"||name=="/noscript"||name=="/svg"||name=="/head") skip=0
    else if (name=="title") intitle=1
    else if (name=="/title") intitle=0
    if (!skip) {
      if (name ~ /^\/?(p|div|tr|ul|ol|table|section|article|header|footer|nav|form|pre|blockquote|dl|dt|dd)$/) blank()
      else if (name=="br") flush()
      else if (name ~ /^h[1-6]$/) { blank(); buf=buf "## " }
      else if (name ~ /^\/h[1-6]$/) blank()
      else if (name=="li") { flush(); buf=buf "* " }
      else if (name=="hr") { blank(); emit("----------------------------------------") }
      else if (name=="a" && match(tag,/href=("[^"]*"|\047[^\047]*\047)/)) {
        h=substr(tag,RSTART+5,RLENGTH-5); h=substr(h,2,length(h)-2); h=dec(h)
        if (h !~ /^(#|javascript:|mailto:|tel:)/ && h!="") {
          if (match(h,/uddg=[^&]*/)) h=urldec(substr(h,RSTART+5,RLENGTH-5))
          nlk++; links[nlk]=resolve(h); buf=buf "[" nlk "]"
        }
      }
      else if (name=="img" && match(tag,/alt="[^"]+"/)) { a=substr(tag,RSTART+5,RLENGTH-6); buf=buf "[img: " dec(a) "]" }
    }
  }
  if (intitle) { if (text!="") title=dec(text) }
  else if (!skip && text!="") buf=buf dec(text)
}
END{
  flush()
  printf "{\"url\":\"%s\",\"title\":\"%s\",\"lines\":[", esc(base), esc(title)
  for(i=0;i<nl && i<1500;i++) printf "%s\"%s\"", (i?",":""), esc(lines[i])
  printf "],\"links\":["
  for(i=1;i<=nlk && i<=400;i++) printf "%s\"%s\"", (i>1?",":""), esc(links[i])
  printf "]}"
}'
rm -f "$F"
