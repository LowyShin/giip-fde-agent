#!/bin/sh
# root 로 실행. /usr/bin/gh 를 dpkg-divert 로 gh.real 로 옮기고 가드를 설치한다.
set -e
here=$(dirname "$(readlink -f "$0")")
if [ "$1" = "--remove" ]; then
  rm -f /usr/bin/gh
  dpkg-divert --rename --remove /usr/bin/gh
  exit 0
fi
[ -x /usr/bin/gh.real ] || dpkg-divert --add --rename --divert /usr/bin/gh.real /usr/bin/gh
install -m 755 "$here/gh" /usr/bin/gh
