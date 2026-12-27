#!/bin/sh
# CLI tests last 30 seconds. Menu sessions follow the app and proxy lifetime. This process owns rollback, independently of the probe.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
mode=${1:-simulate}
case "$mode" in
    live|session)
        [ "$(id -u)" = 0 ] || exit 2
        if [ "$mode" = session ]; then
            owner=$2
            proxy=$3
            expected=$4
            for pid in "$owner" "$proxy"; do
                case "$pid" in ''|0*|*[!0-9]*) exit 2 ;; esac
            done
        fi ;;
    simulate|simulate-failure) ;;
    *) exit 2 ;;
esac
gateway=$(ipconfig getoption en0 router)
printf '%s\n' "$gateway" | awk -F. 'NF!=4 {exit 1} {for(i=1;i<=4;i++) if($i!~/^[0-9]+$/ || $i>255) exit 1} END{if(NR!=1) exit 1}'
vpn=$(scutil --nc status 'Urban VPN Desktop' | awk '$1=="InterfaceName" && $3~/^utun[0-9]+$/ {print $3}')
[ -n "$vpn" ] || exit 3
table() { netstat -rn -f inet; }
table | awk -v gw="$gateway" -v vpn="$vpn" '
 $1=="default" && $4==vpn {tunnel=1}
 $1=="default" && $4=="en0" && $2==gw {wifi=1}
 $1 ~ /\/1$/ {conflict=1}
 END {exit !(tunnel && wifi && !conflict)}' || exit 4
alive() {
    kill -0 "$owner" && kill -0 "$proxy" &&
        [ "$(ipconfig getoption en0 router)" = "$gateway" ] &&
        [ "$vpn" = "$expected" ] &&
        scutil --nc status 'Urban VPN Desktop' | awk -v vpn="$vpn" '
            NR==1 && $1=="Connected" {up=1}
            $1=="InterfaceName" && $3==vpn {found=1}
            END {exit !(up && found)}'
}
if [ "$mode" = session ]; then alive || exit 8; fi
owned=""
change() {
    if [ "$mode" = live ] || [ "$mode" = session ]; then
        if [ "$3" = vpn ]; then
            /sbin/route -n "$1" -net -ifscope "$vpn" "$2" -interface "$vpn" >/dev/null
        else
            /sbin/route -n "$1" -net "$2" "$gateway" >/dev/null
        fi
    else
        echo "$1 $3 $2"
        if [ "$mode" = simulate-failure ] && [ "$3" = direct ] && [ "$2" = 128.0.0.0/1 ]; then return 1; fi
    fi
}
rollback() {
    trap '' HUP INT TERM
    for entry in $owned; do
        kind=${entry%%:*}
        prefix=${entry#*:}
        if [ "$mode" = live ] || [ "$mode" = session ]; then
            table | awk -v p="${prefix%%.*}" -v gw="$gateway" -v kind="$kind" -v vpn="$vpn" '
              $1 ~ ("^" p "([.]0)*/1$") {
                if (kind=="direct" && $2==gw && $4=="en0") found=1
                if (kind=="vpn" && $4==vpn && $3~/I/) found=1
              }
              END {exit !found}' || continue
        fi
        change delete "$prefix" "$kind" || echo 'rollback failed' >&2
    done
    if [ "$mode" = live ] || [ "$mode" = session ]; then
        table | awk '$1~/\/1$/ {exit 1}' || exit 6
    fi
    echo restored
}
trap rollback EXIT
trap 'exit 7' HUP INT TERM
for kind in vpn direct; do
    for prefix in 0.0.0.0/1 128.0.0.0/1; do
        change add "$prefix" "$kind" || exit 5
        owned="$kind:$prefix $owned"
    done
done
if [ "$mode" = session ]; then
    while alive; do sleep 2; done
elif [ "$mode" = live ]; then
    sleep 30
fi
