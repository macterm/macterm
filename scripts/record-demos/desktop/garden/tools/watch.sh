#!/bin/sh
# watch.sh: neutral live output for the Tab previews take. It draws the soil
# moisture of four beds again and again, so that the preview of its tab moves.
i=0
while :; do
  printf '\033[H\033[2J  soil moisture\n\n'
  n=0
  for bed in tomatoes basil carrots beans; do
    n=$((n + 1))
    level=$((8 + (i * n + n * 7) % 24))
    bar=$(printf '%*s' "$level" '' | tr ' ' '#')
    printf '  %-10s \033[3%dm%s\033[0m\n' "$bed" $((n + 1)) "$bar"
  done
  i=$((i + 1))
  sleep 0.3
done
