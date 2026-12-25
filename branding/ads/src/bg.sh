#!/bin/bash
# bg.sh NAME CMD... : runs CMD detached once, log in /content/NAME.log, pid in NAME.pid; a running one is left alone
n=$1; shift; cd /content
if [ -f $n.pid ] && kill -0 $(cat $n.pid) 2>/dev/null; then echo "$n already running"; exit; fi
setsid nohup "$@" > $n.log 2>&1 < /dev/null & echo $! > $n.pid; echo "$n started"
