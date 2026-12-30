# sk-api.sh - the SmartKitten app's way to smartkitten.net. kcd.sh reads this file for /sk/* requests,
# on the local port only, so its helpers (q, json, hdr, deny, jesc, body) are available here.
#
# It sends the same requests as the web app, and only the ones listed in /sk/api. The app never sees the
# tokens: they stay in $SK/session (readable by root only), or in memory without "Remember me".
# The password goes from the app straight into the TLS connection and is never written anywhere.
SK=$KC/smartkitten
SK_RAM=${SK_RAM:-/run/smartkitten}
SK_W=$TMP/sk.$$
umask 077
mkdir -p "$SK" "$SK_RAM" "$SK_W"
trap 'rm -rf "${SK_W:?}"' EXIT
sk_cr=$(printf '\r')

# one server for everything: the site that KITTEN_DIRECT_API in kitten.env belongs to
SK_URL=$(sed -n 's/^KITTEN_DIRECT_API=//p' "${KITTEN_ENV:-/home/root/kitten.env}" 2>/dev/null | sed -n 1p | tr -d "\"'\r")
SK_URL=${SK_URL%/}; SK_URL=${SK_URL%/remarkable-api}
case $SK_URL in https://*) ;; *) SK_URL=https://smartkitten.net;; esac

sk_file() { if [ -s "$SK_RAM/session" ]; then echo "$SK_RAM/session"; else echo "$SK/session"; fi; }
sk_get() { sed -n "s/^$1=//p" "$(sk_file)" 2>/dev/null | sed -n 1p; }
sk_num() { case $1 in ""|*[!0-9]*) deny "400 Bad Request" "bad number";; esac; }
sk_id() { case $1 in ""|*[!0-9A-Za-z_-]*) deny "400 Bad Request" "bad id";; esac; }
sk_size() { wc -c < "$1" | tr -d ' '; }

sk_send() { # METHOD PATH TYPE LENGTH SECONDS ; body on stdin -> SK_CODE, SK_TYPE, $SK_W/body
    at=${SK_URL#https://}; host=${at%%:*}; port=443
    case $at in *:*) port=${at##*:};; esac
    { printf '%s %s HTTP/1.0\r\nHost: %s\r\nUser-Agent: smartkitten-tablet\r\nConnection: close\r\n' "$1" "$2" "$at"
      [ -z "$SK_TOKEN" ] || printf 'Authorization: Bearer %s\r\n' "$SK_TOKEN"
      printf 'Content-Type: %s\r\nContent-Length: %s\r\n\r\n' "$3" "$4"
      cat; } |
        timeout "$5" openssl s_client -quiet -verify_return_error -verify_hostname "$host" \
            -connect "$host:$port" -servername "$host" > "$SK_W/raw" 2>/dev/null
    SK_CODE=""; SK_TYPE=application/json; want=""
    # read takes one byte at a time, so cat gets the body untouched
    { IFS= read -r line; SK_CODE=$(printf '%s' "$line" | cut -d' ' -f2)
      while IFS= read -r line; do
          line=${line%"$sk_cr"}; [ -n "$line" ] || break
          case $line in
              [Cc]ontent-[Tt]ype:*) SK_TYPE=${line#*: };;
              [Cc]ontent-[Ll]ength:*) want=${line#*: };;
          esac
      done
      cat > "$SK_W/body"; } < "$SK_W/raw"
    rm -f "$SK_W/raw"
    case $SK_CODE in [1-5][0-9][0-9]) ;; *) SK_CODE=000;; esac
    # a connection that broke half way is not an answer
    [ -z "$want" ] || [ "$want" = "$(sk_size "$SK_W/body")" ] || SK_CODE=000
}

sk_save() { # FILE ; keeps the tokens from the login or refresh answer in $SK_W/body
    a=$(sed -n 's/.*"access_token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$SK_W/body" | sed -n 1p)
    r=$(sed -n 's/.*"refresh_token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$SK_W/body" | sed -n 1p)
    case $a in ""|*[!0-9A-Za-z._~+/=-]*) return 1;; esac
    case $r in *[!0-9A-Za-z._~+/=-]*) return 1;; esac
    printf 'server=%s\naccess=%s\nrefresh=%s\n' "$SK_URL" "$a" "$r" > "$1.$$" && mv -f "$1.$$" "$1"
}

sk_token() { # a session belongs to the server that issued it
    SK_TOKEN=""; [ "$(sk_get server)" = "$SK_URL" ] && SK_TOKEN=$(sk_get access)
    [ -n "$SK_TOKEN" ]
}

sk_refresh() { # the access token lives for half an hour ; one refresh at a time, the refresh token changes
    old=$SK_TOKEN; n=0
    until mkdir "$SK_RAM/lock" 2>/dev/null; do
        n=$((n + 1)); [ $n -lt 40 ] || { rmdir "$SK_RAM/lock" 2>/dev/null; n=0; }
        sleep 1
    done
    if sk_token && [ "$SK_TOKEN" != "$old" ]; then rmdir "$SK_RAM/lock"; return 0; fi
    rt=$(sk_get refresh); ok=1
    if [ -n "$rt" ]; then
        SK_TOKEN=""; printf '{"refresh_token":"%s"}' "$rt" > "$SK_W/rt"
        sk_send POST /api/v2/account/auth/refresh application/json "$(sk_size "$SK_W/rt")" 30 < "$SK_W/rt"
        rm -f "$SK_W/rt"
        case $SK_CODE in
            200) sk_save "$(sk_file)" && sk_token && ok=0;;
            400|401|403|422) rm -f "$SK_RAM/session" "$SK/session"; SK_CODE=401;;
        esac
    else rm -f "$SK_RAM/session" "$SK/session"; SK_CODE=401; fi
    rmdir "$SK_RAM/lock"; return $ok
}

sk_call() { # METHOD PATH TYPE FILE SECONDS ; signed in, with one refresh when the token has run out
    sk_token || { SK_CODE=401; printf '{"detail":"signed out"}' > "$SK_W/body"; SK_TYPE=application/json; return; }
    sk_send "$1" "$2" "$3" "$(sk_size "$4")" "$5" < "$4"
    [ "$SK_CODE" = 401 ] || return
    sk_refresh && sk_send "$1" "$2" "$3" "$(sk_size "$4")" "$5" < "$4"
}

sk_answer() { # what the server said, as it said it
    [ "$SK_CODE" != 000 ] || deny "502 Bad Gateway" "Could not reach SmartKitten. Check your connection and try again."
    hdr "$SK_CODE Answer" "$SK_TYPE"; cat "$SK_W/body"; exit 0
}
sk_ok() { case $SK_CODE in 2??) return 0;; *) return 1;; esac; }

case $path in
/sk/session)
    in=false; sk_token && in=true
    json "{\"signedIn\":$in,\"server\":\"$(jesc "${SK_URL#https://}")\",\"handle\":\"$(jesc "$(cat /home/root/kitten-handle 2>/dev/null)")\"}";;

/sk/login) # ?remember=1 ; POST body = the web's login request
    [ "$method" = POST ] && [ "$clen" -gt 0 ] && [ "$clen" -le 4096 ] || deny "400 Bad Request" "login details required"
    SK_TOKEN=""
    dd bs="$clen" count=1 iflag=fullblock 2>/dev/null |
        { sk_send POST /api/v2/account/auth/login application/json "$clen" 30; printf '%s\n%s\n' "$SK_CODE" "$SK_TYPE" > "$SK_W/code"; }
    { read -r SK_CODE; read -r SK_TYPE; } < "$SK_W/code"
    [ "$SK_CODE" = 200 ] || sk_answer
    to=$SK_RAM/session; [ "$(q remember)" = 1 ] && to=$SK/session
    rm -f "$SK_RAM/session" "$SK/session"
    sk_save "$to" || deny "502 Bad Gateway" "Sign-in was not completed."
    json '{"ok":true}';;

/sk/logout)
    rm -f "$SK_RAM/session" "$SK/session"; json '{"ok":true}';;

/sk/api) # ?p= one of the web app's requests ; POST body = its JSON
    p=$(q p); m=POST
    case $p in
        account/users/get-current|project/find|document/documents/list|document/documents/create-from-file|document/versions/create) p=/api/v2/$p;;
        remarkable/pdf/tablets/mine) p=/remarkable-api/$p; m=GET;;
        remarkable/pdf/tablets/connect) p=/remarkable-api/$p;;
        *) deny "403 Forbidden" "not a SmartKitten app request";;
    esac
    [ "$clen" -le 1048576 ] || deny "413 Too Large" "request too large"
    body "$SK_W/req"
    sk_call $m "$p" application/json "$SK_W/req" 40
    sk_answer;;

/sk/upload) # ?project= &name= &doc= a document of the library
    project=$(q project); sk_num "$project"
    name=$(q name | tr -d '"\\\r\n/'); [ -n "$name" ] || deny "400 Bad Request" "name required"
    doc=$(q doc); sk_id "$doc"
    wget -q -T 120 -O "$SK_W/file" "$WEB/download/$doc/pdf" 2>/dev/null
    # only the web interface can draw handwriting into a PDF ; one without any, and with all its pages, goes as it is
    sk_pdf() { [ "$(dd if="$SK_W/file" bs=1 count=4 2>/dev/null)" = "%PDF" ]; }
    sk_pdf || { ls "$LIB/$doc" 2>/dev/null | grep -q '\.rm$' || grep -q '"deleted"' "$LIB/$doc.content" 2>/dev/null ||
        cp "$LIB/$doc.pdf" "$SK_W/file" 2>/dev/null; }
    sk_pdf || deny "502 Bad Gateway" "Handwriting can only be sent with Settings > Storage > USB web interface turned on."
    size=$(sk_size "$SK_W/file")
    [ "$size" -le 52428800 ] || deny "413 Too Large" "The file is larger than 50 MB."
    printf '{"project_id":%s,"size_bytes":%s}' "$project" "$size" > "$SK_W/req"
    sk_call POST /api/v2/document/files/check-upload application/json "$SK_W/req" 30
    # like the web app: an older server may not have this check
    sk_ok || [ "$SK_CODE" = 404 ] || sk_answer
    b=----smartkitten$$$(date +%s)
    { for f in "project_id=$project" asset_kind=source create_document=false "idempotency_key=tablet-$project-$(date +%s)-$$"; do
          printf -- '--%s\r\nContent-Disposition: form-data; name="%s"\r\n\r\n%s\r\n' "$b" "${f%%=*}" "${f#*=}"
      done
      printf -- '--%s\r\nContent-Disposition: form-data; name="file"; filename="%s"\r\nContent-Type: application/pdf\r\n\r\n' "$b" "$name"
      cat "$SK_W/file"; printf -- '\r\n--%s--\r\n' "$b"; } > "$SK_W/form"
    sk_call POST /api/v2/document/files/upload "multipart/form-data; boundary=$b" "$SK_W/form" 180
    sk_answer;;

/sk/file) # ?asset= &to=text|image|library &name=
    asset=$(q asset); sk_id "$asset"; to=$(q to)
    printf '{"asset_id":"%s"}' "$asset" > "$SK_W/req"
    sk_call POST /api/v2/document/files/download application/json "$SK_W/req" 180
    sk_ok || sk_answer
    case $to in
        text) hdr "200 OK" "text/plain; charset=utf-8"; dd if="$SK_W/body" bs=1024 count=200 2>/dev/null; exit 0;;
        image) hdr "200 OK" "$SK_TYPE"; cat "$SK_W/body"; exit 0;;
        library)
            name=$(q name | tr -d '"\\\r\n/'); mkdir -p "$SK_W/in"; mv -f "$SK_W/body" "$SK_W/in/$name"
            r=$(kc-import.sh "$SK_W/in/$name" 2>&1) && json '{"ok":true}'
            case $r in *"USB web interface"*) r="To put project files on this tablet, turn on Settings > Storage > USB web interface.";; esac
            deny "502 Bad Gateway" "$(printf '%s' "$r" | tail -n 1)";;
        *) deny "400 Bad Request" "unknown destination";;
    esac;;

/sk/state) # what the app remembers between runs ; POST body = the new JSON
    if [ "$method" = POST ]; then
        body "$SK_W/state"
        [ "$(sk_size "$SK_W/state")" = "$clen" ] && [ "$clen" -gt 0 ] || deny "400 Bad Request" "cut short"
        cp "$SK_W/state" "$SK/state.new" && mv -f "$SK/state.new" "$SK/state.json" || deny "500 Error" "The tablet's storage is full"
        json '{"ok":true}'
    fi
    [ -f "$SK/state.json" ] || json '{}'
    hdr "200 OK" "application/json"; cat "$SK/state.json"; exit 0;;

*) deny "404 Not Found" "unknown endpoint $path";;
esac
