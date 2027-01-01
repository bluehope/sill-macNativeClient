#!/bin/bash
set -eu
cd "$HOME/Library/Caches/SillFit7478"
umask 077
tag=$(cat trial)
[[ $tag =~ ^(base|early|fit|tail|tuned)(step|drag|grid|loss)[0-9]+$ ]] || exit 2
bash host.sh > "$tag.log" 2>&1
