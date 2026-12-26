#!/bin/sh
# map.sh: neutral full-screen picture for the Pinch to zoom take. It fills the
# pane with a planting map of small labels, then waits for Return.
cols=$(tput cols)
lines=$(tput lines)
printf '\033[?1049h\033[H\033[2J\033[?25l'
printf '  planting map\n'
row=0
while [ "$row" -lt $(((lines - 4) / 3)) ]; do
  line=' '
  col=0
  while [ "$col" -lt $(((cols - 2) / 18)) ]; do
    pick=$(((row * 3 + col * 5) % 6))
    case $pick in
      0) plant=basil color=2 ;;
      1) plant=carrot color=3 ;;
      2) plant=tomato color=1 ;;
      3) plant=beans color=6 ;;
      4) plant=kale color=4 ;;
      *) plant=mint color=5 ;;
    esac
    line="$line $(printf '\033[3%sm%-6s\033[0m\033[2m%02d\033[0m' "$color" "$plant" $(((row + col) % 90 + 1)))         "
    col=$((col + 1))
  done
  printf '\n\n%s\n' "$line"
  row=$((row + 1))
done
read -r _
printf '\033[?25h\033[?1049l'
